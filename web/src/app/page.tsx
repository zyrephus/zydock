import { VideoFrame } from "@/components/VideoFrame";
import { AgentGrid } from "@/components/AgentGrid";
import {
  HeroFade,
  MotionRoot,
  PressableLink,
  Reveal,
} from "@/components/Motion";

const GITHUB_URL = "https://github.com/zyrephus/zydock";
const DOWNLOAD_URL =
  "https://github.com/zyrephus/zydock/releases/latest/download/zydock.dmg";
const RELEASES_URL = "https://github.com/zyrephus/zydock/releases";

export default function Home() {
  return (
    <MotionRoot>
      <div className="min-h-screen bg-[#fafafa] text-neutral-950">
        <div className="mx-auto flex min-h-[84vh] w-full max-w-4xl flex-col justify-center px-5 py-10 sm:px-8">
          <HeroFade y={6} delay={0}>
            <header className="mb-4 flex flex-wrap items-center justify-between gap-4">
              <h1 className="text-[15px] font-semibold tracking-tight text-neutral-950">
                zydock
              </h1>

              <nav className="flex items-center gap-2" aria-label="Primary">
                <PressableLink
                  href={GITHUB_URL}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="inline-flex h-9 items-center justify-center gap-2 border border-neutral-300 bg-white px-3.5 text-sm font-medium text-neutral-900 transition-colors hover:border-neutral-950 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-neutral-950 focus-visible:ring-offset-2"
                >
                  <svg
                    className="h-4 w-4 shrink-0"
                    viewBox="0 0 24 24"
                    fill="currentColor"
                    aria-hidden="true"
                  >
                    <path d="M12 0c-6.626 0-12 5.373-12 12 0 5.302 3.438 9.8 8.207 11.387.599.111.793-.261.793-.577v-2.234c-3.338.726-4.033-1.416-4.033-1.416-.546-1.387-1.333-1.756-1.333-1.756-1.089-.745.083-.729.083-.729 1.205.084 1.839 1.237 1.839 1.237 1.07 1.834 2.807 1.304 3.492.997.107-.775.418-1.305.762-1.604-2.665-.305-5.467-1.334-5.467-5.931 0-1.311.469-2.381 1.236-3.221-.124-.303-.535-1.524.117-3.176 0 0 1.008-.322 3.301 1.23.957-.266 1.983-.399 3.003-.404 1.02.005 2.047.138 3.006.404 2.291-1.552 3.297-1.23 3.297-1.23.653 1.653.242 2.874.118 3.176.77.84 1.235 1.911 1.235 3.221 0 4.609-2.807 5.624-5.479 5.921.43.372.823 1.102.823 2.222v3.293c0 .319.192.694.801.576 4.765-1.589 8.199-6.086 8.199-11.386 0-6.627-5.373-12-12-12z" />
                  </svg>
                  GitHub
                </PressableLink>

                <PressableLink
                  href={DOWNLOAD_URL}
                  rel="noopener noreferrer"
                  className="inline-flex h-9 items-center justify-center gap-2 border border-neutral-950 bg-neutral-950 px-3.5 text-sm font-medium text-white transition-colors hover:bg-neutral-800 selection:bg-white selection:text-neutral-950 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-neutral-950 focus-visible:ring-offset-2"
                >
                  <svg
                    className="h-3.5 w-3.5 shrink-0"
                    viewBox="0 0 24 24"
                    fill="currentColor"
                    aria-hidden="true"
                  >
                    <path d="M18.71 19.5c-.83 1.24-1.71 2.45-3.05 2.47-1.34.03-1.77-.79-3.29-.79-1.53 0-2.09.79-3.3.82-1.22.06-2.09-1.17-2.95-2.4-1.95-2.73-3.35-7.72-1.41-11.1 1.03-1.69 2.72-2.77 4.6-2.79 1.24-.02 2.4.84 3.16.84s2.37-1.1 3.99-.93c.68.02 2.6.27 3.83 1.98-.09.06-2.28 1.33-2.25 3.97.02 3.15 2.76 4.2 2.79 4.24-.1.4-.5 1.37-1.07 2.7zM13 3.5c.73-.83 1.94-1.46 2.94-1.5.13 1.17-.34 2.35-1.04 3.19-.69.85-1.83 1.51-2.95 1.42-.15-1.15.41-2.35 1.05-3.11z" />
                  </svg>
                  Download
                </PressableLink>
              </nav>
            </header>
          </HeroFade>

          <HeroFade delay={0.08} y={14}>
            <section aria-label="zydock overview" className="w-full">
              <VideoFrame
                src="/demo.mp4"
                label="Hero notch recording"
                aspectClass="aspect-[1558/700]"
                showNotchHint
                topBezel
              />
            </section>
          </HeroFade>
        </div>

        <main className="mx-auto w-full max-w-4xl px-5 sm:px-8">
          <section
            id="tray"
            aria-label="Tray and clipboard"
            className="border-t border-neutral-200 py-14 sm:py-20"
          >
            <div className="grid gap-10 lg:grid-cols-12 lg:items-center">
              <Reveal className="lg:col-span-5">
                <h2 className="text-2xl font-semibold tracking-tight text-neutral-950">
                  Tray &amp; clipboard
                </h2>
                <p className="mt-2 text-sm leading-relaxed text-neutral-600">
                  Drop files or images straight into the notch, pin items, and
                  access clipboard history.
                </p>
              </Reveal>

              <Reveal delay={0.08} className="lg:col-span-7">
                <VideoFrame
                  src="/demos/tray.mp4"
                  label="Tray & clipboard recording"
                  aspectClass="aspect-[2236/1220]"
                  topBezel
                />
              </Reveal>
            </div>
          </section>

          <section
            id="agents"
            aria-label="Supported coding agents"
            className="border-t border-neutral-200 py-14 sm:py-20"
          >
            <div className="grid gap-10 lg:grid-cols-12 lg:items-start">
              <Reveal delay={0.08} className="lg:col-span-7">
                <VideoFrame
                  src="/demos/agents.mp4"
                  label="Coding agents recording"
                  aspectClass="aspect-[16/10]"
                  topBezel
                />
              </Reveal>

              <Reveal className="lg:col-span-5">
                <h2 className="text-2xl font-semibold tracking-tight text-neutral-950">
                  Coding agents
                </h2>
                <p className="mt-2 text-sm leading-relaxed text-neutral-600">
                  Live session status, permission alerts, and completion peeks.
                </p>

                <AgentGrid />
              </Reveal>
            </div>
          </section>
        </main>

        <footer className="mx-auto mt-8 flex w-full max-w-4xl flex-wrap items-center justify-between gap-4 border-t border-neutral-200 px-5 py-8 text-xs text-neutral-500 sm:px-8">
          <span>zydock · macOS 26+</span>
          <div className="flex items-center gap-5">
            <a
              href={DOWNLOAD_URL}
              rel="noopener noreferrer"
              className="transition-colors hover:text-neutral-950"
            >
              Download
            </a>
            <a
              href={RELEASES_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="transition-colors hover:text-neutral-950"
            >
              Releases
            </a>
            <a
              href={GITHUB_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="transition-colors hover:text-neutral-950"
            >
              GitHub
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
