"use client";

import { useRef, useState, type MouseEvent } from "react";
import "./launch-film.css";

const assets = `${process.env.NEXT_PUBLIC_BASE_PATH ?? ""}/launch`;
const film = `${assets}/Keep3-1080p.mp4`;

export function LaunchFilm() {
  const dialog = useRef<HTMLDialogElement>(null);
  const video = useRef<HTMLVideoElement>(null);
  const [failed, setFailed] = useState(false);

  function watch(event: MouseEvent<HTMLAnchorElement>) {
    const player = video.current;
    const modal = dialog.current;
    if (
      !player ||
      !modal?.showModal ||
      event.button !== 0 ||
      event.metaKey ||
      event.ctrlKey ||
      event.shiftKey ||
      event.altKey
    ) {
      return;
    }

    event.preventDefault();
    modal.showModal();
    // Stay in the click gesture for Safari. Native controls remain available if play is blocked.
    void player.play().catch(() => {
      if (player.error) setFailed(true);
    });
  }

  function reset() {
    video.current?.pause();
    video.current?.load();
    setFailed(false);
  }

  return (
    <>
      <a className="watch-film" href={film} aria-haspopup="dialog" onClick={watch}>
        <svg viewBox="0 0 20 20" width="20" height="20" aria-hidden="true">
          <circle cx="10" cy="10" r="9" fill="none" stroke="currentColor" strokeWidth="1.4" />
          <path d="M8 6.4 13.6 10 8 13.6Z" fill="currentColor" />
        </svg>
        观看发布片
        <span>0:36</span>
      </a>
      <dialog
        className="film-window"
        aria-label="Keep3 发布片"
        ref={dialog}
        onClose={reset}
        onClick={(event) => {
          if (event.target === event.currentTarget) event.currentTarget.close();
        }}
      >
        <button type="button" aria-label="关闭发布片" onClick={() => dialog.current?.close()}>
          <svg viewBox="0 0 20 20" width="20" height="20" aria-hidden="true">
            <path d="m4 4 12 12M16 4 4 16" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" />
          </svg>
        </button>
        <video
          ref={video}
          aria-label="今天，哪三件事最重要？"
          src={film}
          poster={`${assets}/cover.webp`}
          width={1920}
          height={1080}
          preload="none"
          controls
          playsInline
          onError={() => setFailed(true)}
        />
        {failed && <a href={film} download>下载发布片（1080p）</a>}
      </dialog>
    </>
  );
}
