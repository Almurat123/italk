---
name: motion-design
description: High-craft motion graphics choreography (kinetic typography, spring physics, 3-act pacing, data-viz animation, and 16:9 / 9:16 safe zones) for Remotion and interactive web motion.
version: 1.0.0
category: developer
tags: [motion, animation, typography, video, storyboard]
---

# Motion Design & Video Choreography

Apply motion-graphics direction to Remotion MP4 compositions and animated SVG/Canvas explainers.

## 1. 3-Act Storyboard Pacing
- **0.0s – 1.5s (Hook)**: Enter immediately with bold kinetic typography or focal visual — never waste the first second on a blank fade-in.
- **1.5s – 6.5s (Core Beats)**: Advance one clear visual idea every 1.5–2.5 seconds (animated counter, growing bar/line chart, staggered cards, traced map path). Connect beats with scale wipes, clip-path reveals, or shared focal elements.
- **Final 1.5s (Resolve)**: Settle cleanly on the takeaway frame with breathing room to read.

## 2. Physics & Stagger
- Never use flat linear motion for UI/type entrances (reserve linear only for continuous gauges/rotations).
- Use `easeOutExpo` / `easeOutCubic` or damped `spring` for entrances, `easeInCubic` for exits.
- Stagger sibling elements by 2–4 frames (60–120ms at 30fps) so motion feels choreographed rather than robotic.

## 3. Composition & Mobile Legibility
- One hero idea per shot; keep on-screen lines concise (under 14 Chinese characters or 8 English words per line).
- Headline height should be 8%–11% of canvas height; subtitle 3.5%–4.5%.
- High contrast palette (deep cinema charcoal `#09090B` or warm editorial paper + 1 vivid focal accent) with >= 8% edge safe margins (14% top/bottom safe zones on 9:16 vertical video).
