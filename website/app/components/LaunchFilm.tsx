"use client";

import { useRef, useState, type MouseEvent } from "react";
import "./launch-film.css";

const assets = `${process.env.NEXT_PUBLIC_BASE_PATH ?? ""}/launch`;

export function LaunchFilm() {
  const video = useRef<HTMLVideoElement>(null);
  const [phase, setPhase] = useState<"poster" | "loading" | "active" | "error">("poster");

  function play(event: MouseEvent<HTMLButtonElement>) {
    const trigger = event.currentTarget;
    const player = video.current;
    if (!player) return;
    if (phase === "loading") {
      player.load();
      setPhase("poster");
      return;
    }
    if (player.error) player.load();

    setPhase("loading");
    // Start within the user's gesture so mobile browsers allow sound.
    void player.play().then(
      () => {
        setPhase("active");
        if (document.activeElement === trigger) {
          player.focus({ preventScroll: true });
        }
      },
      (error: DOMException) => {
        if (error.name !== "AbortError") setPhase("error");
      },
    );
  }

  return (
    <div className="launch-film">
      <video
        ref={video}
        src={`${assets}/Keep3-1080p.mp4`}
        poster={`${assets}/cards.webp`}
        aria-label="Keep3 发布片，今天哪三件事最重要？"
        width={1920}
        height={1080}
        playsInline
        preload="none"
        controls={phase === "active"}
        tabIndex={phase === "active" ? 0 : -1}
        onError={() => setPhase("error")}
        onEnded={(event) => {
          setPhase("poster");
          event.currentTarget.load();
        }}
      />
      {phase !== "active" && (
        <button
          type="button"
          className="launch-film-play"
          aria-label={
            phase === "loading"
              ? "取消加载"
              : phase === "error" ? "重试播放" : "播放 Keep3 发布片，36 秒"
          }
          aria-busy={phase === "loading"}
          onClick={play}
        >
          <span className="launch-film-icon">
            {phase === "loading" ? (
              <span className="launch-film-spinner" />
            ) : (
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M6.5 4.8c0-1.6 1.55-2.45 2.9-1.65l12.05 7.2c1.27.76 1.27 2.54 0 3.3L9.4 20.85c-1.35.8-2.9-.05-2.9-1.65Z" />
              </svg>
            )}
          </span>
          <span className="launch-film-time">
            {phase === "loading" ? "取消" : phase === "error" ? "重试播放" : "0:36"}
          </span>
        </button>
      )}
    </div>
  );
}
