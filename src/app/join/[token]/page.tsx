import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { redirect } from "next/navigation";
import { Wordmark } from "@/components/wordmark";
import { Avatar, Skeleton } from "@/components/ui/display";
import { Dither } from "@/components/ui/dither";
import type { DitherName } from "@/lib/dither-assets";
import { roleLabel, type WorkspaceSummary } from "@/lib/live";
import { createClient } from "@/lib/supabase/server";
import { JoinButton } from "./join-button";

export const metadata: Metadata = {
  title: "Join a workspace",
  robots: { index: false, follow: false },
};

type Preview = {
  name: string;
  slug: string;
  sigil: DitherName;
  tone: WorkspaceSummary["tone"];
  role: "member" | "viewer";
  boards: string[] | null;
  joined: boolean;
};

export default function JoinPage({ params }: PageProps<"/join/[token]">) {
  return (
    <div className="flex min-h-dvh flex-col px-5 py-6 sm:px-10">
      <Wordmark />
      <main className="mx-auto flex w-full max-w-sm flex-1 flex-col justify-center py-16">
        <Suspense fallback={<Skeleton className="h-72" />}>
          <Invite params={params} />
        </Suspense>
      </main>
    </div>
  );
}

async function Invite({ params }: { params: PageProps<"/join/[token]">["params"] }) {
  const { token } = await params;
  const supabase = await createClient();
  const [{ data: user }, { data }] = await Promise.all([
    supabase.auth.getUser(),
    supabase.rpc("invite_preview", { p_token: token }),
  ]);
  const preview = data as Preview | null;

  if (!preview)
    return (
      <div className="flex flex-col items-center text-center">
        <Dither name="crystal-shard" tone="muted" />
        <h1 className="mt-6 font-display text-3xl">This link doesn’t work</h1>
        <p className="mt-2 text-sm text-ink-2">
          Ask whoever invited you for a new link.
        </p>
        <Link href="/" className="mt-6 text-sm text-lapis underline underline-offset-2">
          Go to Acta
        </Link>
      </div>
    );

  if (preview.joined) redirect(`/${preview.slug}`);
  const signedIn = Boolean(user.user);

  return (
    <div className="flex flex-col items-center text-center">
      <span className="relative">
        <Avatar name={preview.name} sigil={preview.sigil} tone={preview.tone} size="xl" className="size-20" />
      </span>
      <h1 className="mt-6 font-display text-4xl">{preview.name}</h1>
      <p className="mt-2 text-sm text-ink-2">
        {roleLabel[preview.role ?? "member"]}: {preview.boards ? preview.boards.join(", ") : "All non-private boards"}
      </p>
      <div className="mt-8 w-full">
        {signedIn ? (
          <JoinButton token={token} />
        ) : (
          <Link
            href={`/login?next=${encodeURIComponent(`/join/${token}`)}`}
            className="flex h-11 w-full items-center justify-center gap-2 border border-lapis bg-lapis text-sm font-medium text-on-accent hover:bg-lapis/90"
          >
            Sign in to join
          </Link>
        )}
      </div>
    </div>
  );
}
