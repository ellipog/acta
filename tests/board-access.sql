-- Run with psql -v ON_ERROR_STOP=1 -f tests/board-access.sql on a migrated test database.
begin;
do $$
declare
  owner_id uuid := gen_random_uuid();
  guest uuid := gen_random_uuid();
  regular uuid := gen_random_uuid();
  viewer uuid := gen_random_uuid();
  ws uuid;
  calcite uuid;
  other uuid;
  elsewhere uuid;
  link text;
  full_link text;
  key_hash text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  insert into auth.users (id, email) values
    (owner_id, 'owner@example.test'), (guest, 'guest@example.test'), (regular, 'member@example.test'),
    (viewer, 'viewer@example.test');
  insert into public.agent_keys (user_id, name, access, hash, hint) values (guest, 'Test', 'manage', key_hash, 'test');
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  set local role authenticated;
  perform public.create_workspace('Access test', 'access-test', 'Calcite', 'calcite');
  perform public.create_workspace('Elsewhere', 'elsewhere-test', 'Elsewhere', 'elsewhere');
  select id into strict ws from public.workspaces where slug = 'access-test';
  select id into strict calcite from public.boards where workspace_id = ws;
  select id into strict elsewhere from public.boards where slug = 'elsewhere';
  select token into strict full_link from public.workspace_links where workspace_id = ws;
  insert into public.boards (workspace_id, slug, name) values (ws, 'other', 'Other') returning id into other;
  insert into public.tasks (board_id, number, title, status, assignee)
    values (calcite, 1, 'Allowed', 'todo', guest), (other, 1, 'Hidden', 'todo', guest);
  insert into public.comments (board_id, number, body) values (calcite, 1, 'Allowed'), (other, 1, 'Hidden');
  insert into public.activity (board_id, number, text) values (calcite, 1, 'Allowed'), (other, 1, 'Hidden');
  begin
    insert into public.board_invites (workspace_id, role, board_ids) values (ws, 'member', array[elsewhere]);
    raise exception 'Cross-workspace invite accepted';
  exception when insufficient_privilege then null;
  end;
  insert into public.board_invites (workspace_id, role, board_ids) values (ws, 'member', array[calcite])
    returning token into link;
  set local role anon;
  assert public.invite_preview(link)->'boards' = '["Calcite"]'::jsonb;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub', guest::text, true);
  assert public.accept_invite(link) = 'access-test';
  assert public.invite_preview(link) is null;
  perform public.accept_invite(full_link);
  assert (select array_agg(id) from public.boards) = array[calcite];
  assert (select array_agg(title) from public.tasks where assignee = guest) = array['Allowed'];
  assert (select array_agg(body) from public.comments) = array['Allowed'];
  assert (select array_agg(text) from public.activity) = array['Allowed'];
  assert public.board_shelves(other) = '{}'::jsonb;
  assert not exists (select from public.workspace_links);
  assert not public.can(ws, 'boards') and not public.can(ws, 'invite');
  assert not public.board_can(other, 'edit') and public.board_can(calcite, 'edit');
  perform public.apply_board_changes(calcite, '{"created":[{"number":2,"title":"Added","status":"todo"}]}');
  assert exists (select from public.tasks where title = 'Added');
  begin
    perform public.apply_board_changes(other, '{}');
    raise exception 'Hidden board write accepted';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.set_board_access(ws, guest, false, '{}');
    raise exception 'Member granted themselves full access';
  exception when insufficient_privilege then null;
  end;
  set local role service_role;
  assert (select array_agg(id) from public.member_boards where member_id = guest) = array[calcite];
  perform public.agent_apply(key_hash, calcite, '{}');
  begin
    perform public.agent_apply(key_hash, other, '{}');
    raise exception 'Agent wrote to hidden board';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.agent_board(key_hash, ws, other, '{"name":"Hidden"}');
    raise exception 'Agent managed hidden board';
  exception when insufficient_privilege then null;
  end;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub', regular::text, true);
  begin
    perform public.accept_invite(link);
    raise exception 'One-time invite reused';
  exception when no_data_found then null;
  end;
  perform public.accept_invite(full_link);
  assert (select count(*) from public.boards) = 2;
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  insert into public.boards (workspace_id, slug, name) values (ws, 'future', 'Future');
  perform public.set_board_private(calcite, true);
  perform set_config('request.jwt.claim.sub', regular::text, true);
  assert not exists (select from public.boards where id = calcite);
  assert exists (select from public.boards where slug = 'future');
  perform set_config('request.jwt.claim.sub', guest::text, true);
  assert (select array_agg(id) from public.boards) = array[calcite];
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  perform public.set_board_access(ws, guest, true, array[other]);
  perform public.set_board_access(ws, regular, false, array[calcite]);
  insert into public.board_invites (workspace_id, role, board_ids) values (ws, 'viewer', array[calcite])
    returning token into link;
  delete from public.board_invites where token = link;
  assert public.invite_preview(link) is null;
  insert into public.board_invites (workspace_id, role, board_ids) values (ws, 'viewer', array[calcite, other])
    returning token into link;
  perform set_config('request.jwt.claim.sub', viewer::text, true);
  perform public.accept_invite(link);
  assert (select count(*) from public.boards) = 2;
  assert public.board_can(calcite, 'comment') and not public.board_can(calcite, 'edit');
  assert not exists (select from public.board_invites);
  perform set_config('request.jwt.claim.sub', regular::text, true);
  assert (select count(*) from public.boards) = 3;
  perform set_config('request.jwt.claim.sub', guest::text, true);
  assert (select array_agg(id) from public.boards) = array[other];
  assert not public.board_can(calcite, 'edit');
end;
$$;
rollback;
