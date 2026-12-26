---
name: remotion-best-practices
description: Official Remotion programmatic video engineering workflow: deterministic frame-driven animation, React/TSX compositions, captions, and H.264 MP4 rendering on Mac plus iTalk mobile preview.
version: 1.0.0
category: developer
tags: [remotion, video, react, animation, mp4]
---

# Remotion Best Practices (Mac Render + iTalk Mobile Preview)

Use this skill whenever the user asks to create a programmatic video, promo clip, explainer animation, data-viz film, or Remotion project.

## Core Frame-Driven Rules (Mandatory)
1. **100% deterministic frame rendering**: Drive EVERY animation strictly from `useCurrentFrame()`, `useVideoConfig()`, `interpolate(frame, [a, b], [from, to], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.out(Easing.cubic) })`, and `spring({ frame, fps, config: { damping: 14, stiffness: 120 } })`.
2. **Never use CSS `transition`, `@keyframes`, Tailwind `animate-*`, or `setTimeout`**: Headless frame-by-frame rendering captures frames out of wall-clock order and CSS animations flicker or freeze.
3. **Clean composition architecture**:
   - Register compositions in `src/Root.tsx` with `<Composition id="..." component={...} durationInFrames={...} fps={30} width={1920} height={1080} />` (or `1080x1920` for 9:16 Reels/Douyin).
   - Structure scenes with `<AbsoluteFill>` and `<Sequence from={...} durationInFrames={...}>`.
   - Load local assets via `staticFile("...")` and use `calculateMetadata` when duration depends on input props.

## Mac Rendering Workflow
1. Scaffold or open a workspace Remotion project (`npx create-video@latest` or existing `package.json` with `remotion` and `@remotion/cli`).
2. Verify TypeScript builds cleanly (`npx tsc --noEmit`).
3. Render an iPhone-compatible H.264 MP4:
   `npx remotion render src/index.ts <CompositionId> out/video.mp4 --codec h264 --pixel-format yuv420p`
4. Verify the output file exists and has non-zero size (`ls -lh out/video.mp4`).

## Delivering the MP4 to iTalk iPhone
Once rendered, present the MP4 file or HTTPS URL inside an ` ```italk-video ` fence (`{"path":"/abs/path/out/video.mp4","title":"..."}` or `{"url":"https://...mp4","title":"..."}`) so tapping it opens Apple's official native `AVPlayerViewController` directly in iTalk.
