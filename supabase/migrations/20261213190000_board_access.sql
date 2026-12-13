-- Existing memberships still include new workspace boards. A limited membership
-- with no grants (for example after its last board is deleted) sees no boards.
alter table public.members add column limited boolean not null default false,
  add constraint managers_see_all check (not limited or role in ('member', 'viewer'));
alter table public.boards add column private boolean not null default false;

create table public.board_grants (
  workspace_id uuid not null,
  user_id uuid not null,
  board_id uuid not null references public.boards on delete cascade,
  primary key (workspace_id, user_id, board_id),
  foreign key (workspace_id, user_id) references public.members on delete cascade
);
alter table public.board_grants enable row level security;
revoke all on public.board_grants from public, anon, authenticated;
grant select on public.board_grants to authenticated;
create policy "Managers see board grants" on public.board_grants
  for select to authenticated using (public.is_manager(workspace_id));

-- One definition for row security and for server requests that use the service role.
create view public.member_boards with (security_invoker = true) as
  select b.*, m.user_id as member_id, m.role as member_role, m.permissions as member_permissions, w.slug as workspace_slug
  from public.members m join public.boards b on b.workspace_id = m.workspace_id
  join public.workspaces w on w.id = b.workspace_id
  where m.role in ('owner', 'admin') or (not m.limited and not b.private)
    or exists (select 1 from public.board_grants g
               where g.workspace_id = m.workspace_id and g.user_id = m.user_id and g.board_id = b.id);
revoke all on public.member_boards from public, anon, authenticated;
grant select on public.member_boards, public.board_grants to service_role;

create or replace function public.my_board_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select id from public.member_boards where member_id = (select auth.uid());
$$;

create or replace function public.can_edit_board(b uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.member_boards where id = b and member_id = (select auth.uid()));
$$;

create or replace function public.can(ws uuid, what text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select case
      when m.role in ('owner', 'admin') then true
      when m.limited and what in ('boards', 'invite') then false
      when m.permissions ? what then (m.permissions ->> what)::boolean
      when m.role = 'member' then what <> 'invite'
      else what = 'comment'
    end from public.members m where m.workspace_id = ws and m.user_id = (select auth.uid())
  ), false);
$$;

create or replace function public.board_can(b uuid, what text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.member_boards
    where id = b and member_id = (select auth.uid()) and public.can(workspace_id, what));
$$;

-- Tasks, comments, activity, removed lines, suggestions and GitHub task links
-- already use my_board_ids for reads and board_can for writes.
-- INSERT ... RETURNING checks visibility before the new id is in my_board_ids.
alter policy "Members see boards" on public.boards using (
  (not private and public.can(workspace_id, 'boards')) or id in (select public.my_board_ids())
);
alter policy "Members edit boards" on public.boards
  using (id in (select public.my_board_ids())) with check (id in (select public.my_board_ids()));
alter policy "People delete their comments" on public.comments
  using ((author = (select auth.uid()) and board_id in (select public.my_board_ids())) or public.board_admin(board_id));
alter policy "People remove their activity" on public.activity
  using (actor = (select auth.uid()) and board_id in (select public.my_board_ids()));
create policy "Only accessible task votes" on public.task_votes as restrictive to authenticated
  using (board_id in (select public.my_board_ids()));
create policy "Only accessible suggestion votes" on public.suggestion_votes as restrictive to authenticated
  using (suggestion_id in (select id from public.suggestions));
alter policy "Members see their workspace's GitHub" on public.github_installations
  using (public.is_manager(workspace_id) or exists (
    select 1 from public.github_repos r where r.installation_id = github_installations.id
  ));

create function public.set_board_private(p_board uuid, p_private boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.boards set private = p_private where id = p_board and public.is_manager(workspace_id);
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
end;
$$;

create function public.set_board_access(p_workspace uuid, p_user uuid, p_limited boolean, p_boards uuid[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_manager(p_workspace) or p_boards is null or (p_limited and cardinality(p_boards) = 0) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  update public.members set limited = p_limited
    where workspace_id = p_workspace and user_id = p_user and role in ('member', 'viewer');
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
  delete from public.board_grants where workspace_id = p_workspace and user_id = p_user;
  insert into public.board_grants (workspace_id, user_id, board_id)
    select p_workspace, p_user, b.id from public.boards b
    where b.workspace_id = p_workspace and b.id = any(p_boards) and (p_limited or b.private);
  if (select count(*) from public.board_grants where workspace_id = p_workspace and user_id = p_user)
      <> cardinality(p_boards) then
    raise exception 'Invalid board selection' using errcode = '22023';
  end if;
end;
$$;
revoke execute on function public.set_board_private(uuid, boolean), public.set_board_access(uuid, uuid, boolean, uuid[])
  from public, anon;
grant execute on function public.set_board_private(uuid, boolean), public.set_board_access(uuid, uuid, boolean, uuid[])
  to authenticated;

-- Separate from the reusable workspace link. Only the database chooses the token.
create table public.board_invites (
  token text primary key default 'b_' || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  workspace_id uuid not null references public.workspaces on delete cascade,
  role text not null check (role in ('member', 'viewer')),
  board_ids uuid[] not null check (cardinality(board_ids) > 0),
  created_at timestamptz not null default now()
);
create index board_invites_workspace on public.board_invites (workspace_id);
alter table public.board_invites enable row level security;
revoke all on public.board_invites from public, anon, authenticated;
grant select, delete, insert (workspace_id, role, board_ids) on public.board_invites to authenticated;
create policy "Managers see board invites" on public.board_invites
  for select to authenticated using (public.is_manager(workspace_id));
create policy "Managers revoke board invites" on public.board_invites
  for delete to authenticated using (public.is_manager(workspace_id));
create policy "Managers invite to selected boards" on public.board_invites
  for insert to authenticated with check (public.is_manager(workspace_id) and
    cardinality(board_ids) = (select count(*) from public.boards b
      where b.workspace_id = board_invites.workspace_id and b.id = any(board_ids)));

create or replace function public.invite_preview(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  with invite as (
    select workspace_id, 'member' as role, null::uuid[] as board_ids
    from public.workspace_links where token = p_token and left(p_token, 2) <> 'b_'
    union all
    select workspace_id, role, board_ids from public.board_invites where token = p_token
  )
  select jsonb_build_object(
    'name', w.name, 'slug', w.slug, 'sigil', w.sigil, 'tone', w.tone, 'role', i.role,
    'boards', case when i.board_ids is not null then names.boards end,
    'members', (select count(*) from public.members m where m.workspace_id = w.id),
    'joined', public.is_member(w.id)
  )
  from invite i join public.workspaces w on w.id = i.workspace_id
  cross join lateral (
    select array_agg(b.name order by b.name) as boards, count(*) as n from public.boards b
    where b.workspace_id = w.id and b.id = any(i.board_ids)
  ) names
  where i.board_ids is null or names.n = cardinality(i.board_ids);
$$;

create or replace function public.accept_invite(p_token text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  ws public.workspaces;
  invite public.board_invites;
  granted int;
begin
  if me is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if left(p_token, 2) = 'b_' then
    select * into invite from public.board_invites where token = p_token for update;
    select * into ws from public.workspaces where id = invite.workspace_id;
  else
    select w.* into ws from public.workspace_links l join public.workspaces w on w.id = l.workspace_id
      where l.token = p_token;
  end if;
  if ws.id is null then raise exception 'Invalid invitation' using errcode = 'P0002'; end if;
  insert into public.members (workspace_id, user_id, role, limited, permissions)
    values (ws.id, me, coalesce(invite.role, 'member'), invite.token is not null,
      case when invite.role = 'member' then '{"roadmap":false}'::jsonb else '{}'::jsonb end)
    on conflict do nothing;
  -- Joining again never replaces an existing role or widens a limited membership.
  if found and invite.token is not null then
    insert into public.board_grants (workspace_id, user_id, board_id)
      select ws.id, me, b.id from public.boards b where b.workspace_id = ws.id and b.id = any(invite.board_ids);
    get diagnostics granted = row_count;
    if granted <> cardinality(invite.board_ids) then
      raise exception 'Invalid invitation' using errcode = 'P0002';
    end if;
    delete from public.board_invites where token = p_token;
  end if;
  return ws.slug;
end;
$$;

-- These service-only routines act as a member but bypass RLS.
create or replace function public.agent_apply(p_key text, p_board uuid, p_changes jsonb, p_live int[] default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  ws uuid;
begin
  select workspace_id into ws from public.boards where id = p_board;
  perform public.agent_act(p_key, case when p_changes ?| array['board', 'declined'] then 'manage' else 'write' end, ws);
  if not public.can_edit_board(p_board) then raise exception 'Not allowed' using errcode = '42501'; end if;
  if exists (
    select 1 from unnest(p_live) as l(number)
    where not exists (
      select 1 from public.tasks x where x.board_id = p_board and x.number = l.number and x.deleted_at is null
    )
  ) then
    raise exception 'No such task' using errcode = 'P0002';
  end if;
  return public.apply_board_changes(
    p_board,
    p_changes - array['uncomments', 'unactivity', 'voted', 'unvoted', 'suggested', 'suggestionVoted', 'suggestionUnvoted']
  );
end;
$$;

create or replace function public.agent_board(p_key text, p_workspace uuid, p_board uuid, p_fields jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  me uuid := public.agent_act(p_key, 'manage', p_workspace);
  b public.boards;
begin
  if not public.can(p_workspace, 'boards') or (p_board is not null and not public.can_edit_board(p_board)) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_board is null then
    insert into public.boards (workspace_id, slug, name, prefix, created_by)
    values (p_workspace, p_fields ->> 'slug', btrim(p_fields ->> 'name'), public.board_prefix(p_fields ->> 'name'), me)
    returning * into b;
  else
    update public.boards set
      name = case when p_fields ? 'name' then btrim(p_fields ->> 'name') else name end,
      labels = case when p_fields ? 'labels' then p_fields -> 'labels' else labels end,
      projects = case when p_fields ? 'projects' then p_fields -> 'projects' else projects end,
      fields = case when p_fields ? 'fields' then p_fields -> 'fields' else fields end,
      status_names = case when p_fields ? 'status_names' then p_fields -> 'status_names' else status_names end,
      icon = case when p_fields ? 'icon' then p_fields ->> 'icon' else icon end
    where id = p_board and workspace_id = p_workspace returning * into b;
    if b.id is null then raise exception 'No such board' using errcode = 'P0002'; end if;
  end if;
  return jsonb_build_object('id', b.id, 'slug', b.slug, 'name', b.name, 'prefix', b.prefix);
end;
$$;

create or replace function public.agent_edit_comment(p_key text, p_comment uuid, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  c public.comments;
  ws uuid;
begin
  select * into c from public.comments where id = p_comment;
  select workspace_id into ws from public.boards where id = c.board_id;
  perform public.agent_act(p_key, 'write', ws);
  if not public.board_can(c.board_id, 'comment')
    or c.agent_key is distinct from nullif(current_setting('acta.key', true), '')::uuid then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  update public.comments set body = p_body where id = p_comment;
end;
$$;

create or replace function public.github_apply(p_repo bigint, p_actor uuid, p_changes jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  board uuid;
  installer uuid;
  who uuid;
begin
  select b.id, i.installed_by into board, installer
  from public.github_repos r join public.boards b on b.id = r.board_id
  join public.github_installations i on i.id = r.installation_id and i.workspace_id = b.workspace_id
  where r.id = p_repo;
  if board is null then raise exception 'No such board' using errcode = 'P0002'; end if;
  foreach who in array array[p_actor, installer] loop
    continue when who is null;
    perform set_config('request.jwt.claim.sub', who::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', who, 'role', 'authenticated')::text, true);
    exit when public.board_can(board, 'edit');
    who := null;
  end loop;
  if who is null then raise exception 'No connected editor' using errcode = '42501'; end if;
  perform set_config('acta.via', 'GitHub', true);
  perform set_config('acta.key', 'github', true);
  return public.apply_board_changes(
    board,
    p_changes - array['uncomments', 'unactivity', 'voted', 'unvoted', 'suggested', 'suggestionVoted',
      'suggestionUnvoted', 'deleted', 'board', 'declined']
  );
end;
$$;
