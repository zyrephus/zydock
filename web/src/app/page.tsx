import { AgentGrid } from "@/components/AgentGrid";
import { VideoFrame } from "@/components/VideoFrame";
import {
  HeroFade,
  MotionRoot,
  PressableLink,
  Reveal,
} from "@/components/Motion";
import { DOWNLOAD_URL, GITHUB_URL, RELEASES_URL } from "@/lib/zydock";

export default function Home() {
  return (
    <MotionRoot>
      <div className="min-h-screen bg-white text-neutral-950">
        {/* Ultra-clean Swiss header */}
        <header className="mx-auto flex w-full max-w-5xl items-center justify-between border-b border-neutral-200/70 px-6 py-5 sm:px-10">
          <div className="flex items-center">
            <span className="text-[17px] font-semibold tracking-tight text-neutral-950">
              zydock
            </span>
          </div>

          <nav className="flex items-center gap-3 text-[14px] font-medium">
            <PressableLink
              href={GITHUB_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="inline-flex h-10 items-center gap-2 border border-neutral-200 bg-white px-4 text-neutral-700 transition-colors hover:border-neutral-950 hover:text-neutral-950"
            >
              <svg
                className="h-4 w-4 shrink-0"
                viewBox="0 0 24 24"
                fill="currentColor"
                aria-hidden="true"
              >
                <path d="M12 0c-6.626 0-12 5.373-12 12 0 5.302 3.438 9.8 8.207 11.387.599.111.793-.261.793-.577v-2.234c-3.338.726-4.033-1.416-4.033-1.416-.546-1.387-1.333-1.756-1.333-1.756-1.089-.745.083-.729.083-.729 1.205.084 1.839 1.237 1.839 1.237 1.07 1.834 2.807 1.304 3.492.997.107-.775.418-1.305.762-1.604-2.665-.305-5.467-1.334-5.467-5.931 0-1.311.469-2.381 1.236-3.221-.124-.303-.535-1.524.117-3.176 0 0 1.008-.322 3.301 1.23.957-.266 1.983-.399 3.003-.404 1.02.005 2.047.138 3.006.404 2.291-1.552 3.297-1.23 3.297-1.23.653 1.653.242 2.874.118 3.176.77.84 1.235 1.911 1.235 3.221 0 4.609-2.807 5.624-5.479 5.921.43.372.823 1.102.823 2.222v3.293c0 .319.192.694.801.576 4.765-1.589 8.199-6.086 8.199-11.386 0-6.627-5.373-12-12-12z" />
              </svg>
              <span>GitHub</span>
            </PressableLink>

            <PressableLink
              href={DOWNLOAD_URL}
              rel="noopener noreferrer"
              className="inline-flex h-10 items-center gap-2 border border-neutral-950 bg-neutral-950 px-4 text-white transition-colors hover:bg-neutral-800 selection:bg-white selection:text-neutral-950"
            >
              <svg
                className="h-4 w-4 shrink-0"
                viewBox="0 0 24 24"
                fill="currentColor"
                aria-hidden="true"
              >
                <path d="M18.71 19.5c-.83 1.24-1.71 2.45-3.05 2.47-1.34.03-1.77-.79-3.29-.79-1.53 0-2.09.79-3.3.82-1.22.06-2.09-1.17-2.95-2.4-1.95-2.73-3.35-7.72-1.41-11.1 1.03-1.69 2.72-2.77 4.6-2.79 1.24-.02 2.4.84 3.16.84s2.37-1.1 3.99-.93c.68.02 2.6.27 3.83 1.98-.09.06-2.28 1.33-2.25 3.97.02 3.15 2.76 4.2 2.79 4.24-.1.4-.5 1.37-1.07 2.7zM13 3.5c.73-.83 1.94-1.46 2.94-1.5.13 1.17-.34 2.35-1.04 3.19-.69.85-1.83 1.51-2.95 1.42-.15-1.15.41-2.35 1.05-3.11z" />
              </svg>
              <span>Download</span>
            </PressableLink>
          </nav>
        </header>

        {/* Editorial Hero */}
        <section className="mx-auto w-full max-w-5xl px-6 pt-16 pb-20 sm:px-10 sm:pt-24 sm:pb-24">
          <HeroFade y={10} delay={0}>
            <div className="grid gap-8 lg:grid-cols-12 lg:items-end">
              <div className="lg:col-span-8">
                <h1 className="text-4xl font-normal tracking-[-0.04em] text-neutral-950 sm:text-[54px] sm:leading-[1.04]">
                  Finally, a reason for the notch.
                </h1>
              </div>
              <div className="lg:col-span-4 lg:pb-1">
                <p className="text-[14px] leading-relaxed text-neutral-500">
                  Files, clipboard history, and live coding agent sessions—all
                  in one calm surface.
                </p>
              </div>
            </div>
          </HeroFade>

          <HeroFade y={14} delay={0.1} className="mt-14">
            <VideoFrame
              src="/demo.mp4"
              label="Hero notch recording"
              aspectClass="aspect-[1558/700]"
              showNotchHint
              topBezel
              className="rounded-md border-neutral-200/80 shadow-[0_24px_70px_-24px_rgba(0,0,0,0.08)]"
            />
          </HeroFade>
        </section>

        {/* Feature Sections */}
        <main className="mx-auto w-full max-w-5xl px-6 pb-24 sm:px-10">
          <section className="border-t border-neutral-200/70 py-16 sm:py-24">
            <div className="grid gap-10 lg:grid-cols-12 lg:items-start">
              <Reveal className="lg:col-span-4">
                <h2 className="text-xl font-medium tracking-tight text-neutral-950">
                  Tray &amp; clipboard
                </h2>
                <p className="mt-3 text-[14px] leading-relaxed text-neutral-500">
                  Drop files or images straight into the notch, pin items, and
                  access clipboard history.
                </p>
              </Reveal>

              <Reveal delay={0.08} className="lg:col-span-8">
                <VideoFrame
                  src="/demos/tray.mp4"
                  label="Tray & clipboard recording"
                  aspectClass="aspect-[2236/1220]"
                  topBezel
                  className="rounded-md border-neutral-200/80 shadow-[0_20px_60px_-24px_rgba(0,0,0,0.07)]"
                />
              </Reveal>
            </div>
          </section>

          <section className="border-t border-neutral-200/70 py-16 sm:py-24">
            <div className="grid gap-10 lg:grid-cols-12 lg:items-start">
              <Reveal delay={0.08} className="lg:col-span-8">
                <VideoFrame
                  src="/demos/agents.mp4"
                  label="Coding agents recording"
                  aspectClass="aspect-[16/10]"
                  topBezel
                  className="rounded-md border-neutral-200/80 shadow-[0_20px_60px_-24px_rgba(0,0,0,0.07)]"
                />
              </Reveal>

              <Reveal className="lg:col-span-4">
                <h2 className="text-xl font-medium tracking-tight text-neutral-950">
                  Agents
                </h2>
                <p className="mt-3 text-[14px] leading-relaxed text-neutral-500">
                  Live coding session status, permission alerts, and completion
                  peeks.
                </p>

                <AgentGrid />
              </Reveal>
            </div>
          </section>
        </main>

        <footer className="mx-auto flex w-full max-w-5xl items-center justify-between border-t border-neutral-200/70 px-6 py-8 text-[12px] text-neutral-400 sm:px-10">
          <span>zydock · macOS 26+</span>
          <div className="flex items-center gap-5">
            <a
              href={RELEASES_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="transition-colors hover:text-neutral-950"
            >
              Releases
            </a>
            <a
              href={`${GITHUB_URL}/blob/main/LICENSE`}
              target="_blank"
              rel="noopener noreferrer"
              className="transition-colors hover:text-neutral-950"
            >
              MIT
            </a>
          </div>
        </footer>
      </div>
    </MotionRoot>
  );
}
