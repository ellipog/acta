import { useSyncExternalStore } from "react";
import { boardTotal, shelfCounts } from "./board-shelves";
import type { BoardState } from "./board-store";
import type { LiveBoard } from "./live";

// Boards this tab has already shown or fetched ahead, so going back to one shows it straight away. Each entry
// holds the board as it last stood and when that was, so only what changed since has to be read. It lives in
// memory only: a reload reads everything from the server again

export type CachedBoard = LiveBoard & { cachedAt: number };

const boards = new Map<string, CachedBoard>();
// Snapshots older than this are thrown away rather than shown and corrected
const KEEP = 30 * 60_000;
// A whole board can be megabytes, so only the most recently used few stay
const MAX = 8;

export const boardPath = (workspace: string, board: string) => `${workspace}/${board}`;

function fresh(path: string) {
  const hit = boards.get(path);
  if (hit && Date.now() - hit.cachedAt > KEEP) {
    boards.delete(path);
    return null;
  }
  return hit ?? null;
}

/** A board kept for showing. Asking counts as using it, so it's the last to go */
export function cachedBoard(path: string): CachedBoard | null {
  if (typeof window === "undefined") return null;
  const hit = fresh(path);
  if (!hit) return null;
  boards.delete(path);
  boards.set(path, hit);
  return hit;
}

/** The same without counting as a use, for checking what's kept */
export const peekBoard = (path: string) => (typeof window === "undefined" ? null : fresh(path));

/** Whether a board read ahead has room, without pushing out one that was looked at */
export function roomAhead() {
  for (const path of [...boards.keys()]) fresh(path);
  return boards.size < MAX;
}

/** Keeps a board's state. `at` is when the state was last known to be complete. A board read `ahead` of being
 * looked at only takes free room, and doesn't count as used */
export function rememberBoard(live: LiveBoard, state: BoardState, at: number, { ahead = false } = {}) {
  const path = boardPath(live.workspace.slug, live.board.slug);
  // Archived tasks don't count, and neither do they beside the board's name. Tasks still on the server do
  const total = boardTotal(shelfCounts(state));
  if (total !== undefined) setCount(live.board.id, total);
  const entry = { ...live, state, at, cachedAt: Date.now() };
  if (ahead) {
    if (boards.has(path) || roomAhead()) boards.set(path, entry);
    return;
  }
  boards.delete(path);
  boards.set(path, entry);
  while (boards.size > MAX) boards.delete(boards.keys().next().value!);
}

export function forgetBoard(path: string) {
  boards.delete(path);
}

/** Follows a board to its new address */
export function moveBoard(from: string, to: string, slug: string) {
  const hit = boards.get(from);
  if (!hit) return;
  boards.delete(from);
  boards.set(to, { ...hit, board: { ...hit.board, slug } });
}

// Each workspace's frame: who you are, its boards and people. Enough to draw the sidebar while a board loads
export type Shell = Pick<LiveBoard, "me" | "workspace" | "workspaces" | "boards" | "members">;
const shells = new Map<string, Shell>();

export function rememberShell(live: Shell) {
  const visible = new Set(live.boards.map((b) => b.id));
  for (const [path, cached] of boards) {
    if (cached.me.id !== live.me.id || (cached.workspace.id === live.workspace.id && !visible.has(cached.board.id)))
      boards.delete(path);
  }
  shells.set(live.workspace.slug, {
    me: live.me,
    workspace: live.workspace,
    workspaces: live.workspaces,
    boards: live.boards,
    members: live.members,
  });
  const known: Record<string, number> = {};
  const yours: Record<string, number> = {};
  for (const b of live.boards) {
    if (b.count !== undefined) known[b.id] = b.count;
    if (b.mine !== undefined) yours[b.id] = b.mine;
  }
  setCounts(known);
  setMine(yours);
}

export const cachedShell = (slug: string) => (typeof window === "undefined" ? null : (shells.get(slug) ?? null));

// How many tasks each board holds, kept current for the sidebar
let counts: Record<string, number> = {};
const listeners = new Set<() => void>();

export function setCounts(next: Record<string, number>) {
  if (Object.entries(next).every(([id, n]) => counts[id] === n)) return;
  counts = { ...counts, ...next };
  listeners.forEach((l) => l());
}

export const setCount = (id: string, n: number) => setCounts({ [id]: n });

const subscribe = (l: () => void) => {
  listeners.add(l);
  return () => void listeners.delete(l);
};
const none: Record<string, number> = {};

export function useCounts() {
  return useSyncExternalStore(
    subscribe,
    () => counts,
    () => none,
  );
}

// How many open tasks on each board are yours, for My tasks in the sidebar. Kept the same way
let mine: Record<string, number> = {};
const mineListeners = new Set<() => void>();

export function setMine(next: Record<string, number>) {
  if (Object.entries(next).every(([id, n]) => mine[id] === n)) return;
  mine = { ...mine, ...next };
  mineListeners.forEach((l) => l());
}

const subscribeMine = (l: () => void) => {
  mineListeners.add(l);
  return () => void mineListeners.delete(l);
};

/** Your open tasks across the given boards, from the freshest count known for each */
export function useMine(boards: { id: string; mine?: number }[]) {
  const known = useSyncExternalStore(
    subscribeMine,
    () => mine,
    () => none,
  );
  return boards.reduce((sum, b) => sum + (known[b.id] ?? b.mine ?? 0), 0);
}
