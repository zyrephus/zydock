"use client";

import { useEffect, useRef, useState } from "react";

interface VideoFrameProps {
  src: string;
  label: string;
  aspectClass?: string;
  showNotchHint?: boolean;
  topBezel?: boolean;
  className?: string;
}

export function VideoFrame({
  src,
  label,
  aspectClass = "aspect-[16/9]",
  showNotchHint = false,
  topBezel = false,
  className = "",
}: VideoFrameProps) {
  const videoRef = useRef<HTMLVideoElement>(null);
  const [hasVideo, setHasVideo] = useState(true);

  const webmSrc = src.replace(/\.mp4$/, ".webm");

  useEffect(() => {
    const video = videoRef.current;
    if (!video || !hasVideo) return;
    video.muted = true;
    video.loop = true;
    void video.play().catch(() => {});
  }, [hasVideo, src]);

  return (
    <div
      className={`w-full select-none overflow-hidden border border-neutral-200 bg-neutral-100 ${className}`}
    >
      {topBezel && (
        <div aria-hidden="true" className="h-2.5 w-full bg-black" />
      )}
      <div className={`relative w-full overflow-hidden ${aspectClass}`}>
        {hasVideo ? (
          <div className="relative h-full w-full bg-neutral-950">
            <video
              key={src}
              ref={videoRef}
              className="pointer-events-none h-full w-full object-cover object-top"
              autoPlay
              loop
              muted
              playsInline
              disablePictureInPicture
              preload="auto"
              onEnded={(e) => {
                const v = e.currentTarget;
                v.currentTime = 0;
                void v.play().catch(() => {});
              }}
              onError={() => setHasVideo(false)}
            >
              <source src={src} type="video/mp4" />
              <source
                src={webmSrc}
                type="video/webm"
                onError={() => setHasVideo(false)}
              />
            </video>
          </div>
        ) : (
          <div className="relative flex h-full w-full flex-col items-center justify-center bg-neutral-100 px-6 text-center">
            {showNotchHint && (
              <div
                aria-hidden="true"
                className="absolute top-0 left-1/2 h-5 w-32 -translate-x-1/2 bg-neutral-900"
              />
            )}
            <p className="text-sm font-medium text-neutral-700">{label}</p>
            <p className="mt-1 font-mono text-xs text-neutral-400">
              web/public{src}
            </p>
          </div>
        )}
      </div>
    </div>
  );
}
