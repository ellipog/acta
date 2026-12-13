"use client";

import { useState, useTransition } from "react";
import { Button } from "@/components/ui/button";
import { Checkbox, Segmented, Switch } from "@/components/ui/controls";
import { Dialog, DialogClose, DialogContent, DialogTrigger } from "@/components/ui/dialog";
import { Icon } from "@/components/ui/icons";
import { Input } from "@/components/ui/input";
import { toast } from "@/components/ui/toast";
import { createBoardInvite, revokeBoardInvite, setBoardAccess, setBoardPrivate, type ActionResult } from "@/lib/actions";
import { roleLabel, type Member } from "@/lib/live";

export type AccessBoard = { id: string; name: string; private: boolean; published: boolean };
export type BoardAccess = {
  grants: { user_id: string; board_id: string }[];
  invites: { token: string; role: "member" | "viewer"; board_ids: string[] }[];
};

function notify(result: ActionResult) {
  if (result) toast({ icon: result.ok ? "check" : "x", title: result.message });
  return result?.ok;
}

export function InviteLink({ url }: { url: string }) {
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(url);
      toast({ icon: "link", title: "Invite link copied", duration: 2400 });
    } catch {
      toast({ icon: "x", title: "Select the link and copy it manually." });
    }
  };
  return (
    <div className="mt-2 flex gap-2">
      <Input readOnly value={url} onFocus={(e) => e.currentTarget.select()} className="font-mono text-xs" aria-label="Invite link" />
      <Button onClick={copy} variant="primary"><Icon name="copy" /> Copy</Button>
    </div>
  );
}

export function AccessMode({ limited, change }: { limited: boolean; change: (limited: boolean) => void }) {
  return (
    <Segmented
      aria-label="Board access"
      value={limited ? "selected" : "workspace"}
      onValueChange={(v) => change(v === "selected")}
      options={[{ value: "workspace", label: "Workspace" }, { value: "selected", label: "Selected boards" }]}
    />
  );
}

function BoardChoices({ boards, selected, change }: {
  boards: AccessBoard[];
  selected: string[];
  change: (ids: string[]) => void;
}) {
  return (
    <div className="max-h-[min(36dvh,16rem)] overflow-y-auto border border-line">
      {boards.map((b) => (
        <label key={b.id} className="flex cursor-pointer items-center gap-2.5 px-3 py-2 text-sm hover:bg-sunken">
          <Checkbox checked={selected.includes(b.id)}
            onCheckedChange={(on) => change(on ? [...selected, b.id] : selected.filter((id) => id !== b.id))} />
          <span className="min-w-0 flex-1 truncate">{b.name}</span>
          {b.private && <span className="text-xs text-ink-3">Private</span>}
        </label>
      ))}
    </div>
  );
}

export function BoardInvites({ workspace, origin, boards, invites }: {
  workspace: string;
  origin: string;
  boards: AccessBoard[];
  invites: BoardAccess["invites"];
}) {
  const [role, setRole] = useState<"member" | "viewer">("member");
  const [selected, setSelected] = useState<string[]>([]);
  const [pending, start] = useTransition();
  return (
    <div className="grid gap-3">
      <BoardChoices boards={boards} selected={selected} change={setSelected} />
      <Segmented aria-label="Role" value={role} onValueChange={setRole}
        options={[{ value: "member", label: "Member" }, { value: "viewer", label: "Viewer" }]} />
      <Button variant="primary" disabled={pending || !selected.length}
        onClick={() => start(async () => {
          if (notify(await createBoardInvite(workspace, role, selected))) setSelected([]);
        })}>
        Create one-time link
      </Button>
      {invites.map((invite) => {
        const names = boards.filter((b) => invite.board_ids.includes(b.id)).map((b) => b.name);
        const valid = names.length === invite.board_ids.length;
        return (
          <div key={invite.token} className="min-w-0 border-t border-line pt-3">
            <div className="flex items-center justify-between gap-3 text-xs">
              <span className="break-words">{roleLabel[invite.role]}: {valid ? names.join(", ") : "Board removed"}</span>
              <button className="text-hematite hover:underline" disabled={pending}
                onClick={() => start(async () => { notify(await revokeBoardInvite(invite.token)); })}>
                Revoke
              </button>
            </div>
            {valid && <InviteLink url={`${origin}/join/${invite.token}`} />}
          </div>
        );
      })}
    </div>
  );
}

export function MemberAccess({ workspace, member, boards, grants }: {
  workspace: string;
  member: Member;
  boards: AccessBoard[];
  grants: BoardAccess["grants"];
}) {
  const [open, setOpen] = useState(false);
  const [pending, start] = useTransition();
  const [limited, setLimited] = useState(false);
  const [selected, setSelected] = useState<string[]>([]);
  const given = grants.filter((g) => g.user_id === member.id).map((g) => g.board_id);
  const choices = limited ? boards : boards.filter((b) => b.private);
  const ids = choices.filter((b) => selected.includes(b.id)).map((b) => b.id);
  const names = boards.filter((b) => given.includes(b.id)).map((b) => b.name);
  return (
    <Dialog open={open} onOpenChange={(next) => {
      if (next) {
        setLimited(!!member.limited);
        setSelected(given);
      }
      setOpen(next);
    }}>
      <DialogTrigger className="block max-w-full truncate text-xs text-lapis hover:underline" aria-label={`Edit board access for ${member.name}`}>
        {member.limited ? names.join(", ") || "No boards" : "Workspace boards"} <Icon name="pencil" size="sm" className="inline" />
      </DialogTrigger>
      <DialogContent title={`Board access for ${member.name}`} aria-describedby={undefined}>
        <div className="grid gap-3">
          <AccessMode limited={limited} change={setLimited} />
          {!limited && <p className="text-xs text-ink-2">All non-private boards, including future ones{choices.length ? ", plus any checked here" : ""}.</p>}
          {!!choices.length && <BoardChoices boards={choices} selected={selected} change={setSelected} />}
          <div className="flex justify-end gap-2">
            <DialogClose asChild><Button variant="ghost">Cancel</Button></DialogClose>
            <Button variant="primary" disabled={pending || (limited && !ids.length)}
              onClick={() => start(async () => {
                if (notify(await setBoardAccess(workspace, member.id, limited, ids))) setOpen(false);
              })}>
              Save access
            </Button>
          </div>
        </div>
      </DialogContent>
    </Dialog>
  );
}

export function PrivateBoard({ board }: { board: AccessBoard }) {
  const [pending, start] = useTransition();
  return (
    <div className="mt-1">
      <label className="inline-flex items-center gap-2 text-xs">
        <Switch checked={board.private} disabled={pending} aria-label={`Private: ${board.name}`}
          onCheckedChange={(value) => start(async () => { notify(await setBoardPrivate(board.id, value)); })} />
        Private
      </label>
      {board.private && board.published && <p className="text-xs text-ink-2">The roadmap is still public.</p>}
    </div>
  );
}
