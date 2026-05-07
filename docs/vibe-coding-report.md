# Vibe Coding Report — Building AI Render for SketchUp

[English](vibe-coding-report.md) | [繁體中文](vibe-coding-report.zh-TW.md)

> **Author:** ftll574
> **Collaborator:** Claude (Anthropic)
> **Format:** Single conversational session, ~30 turns
> **Outcome:** Shipped plugin (`v0.1`), `.rbz` installer, full test loop

The README is the build log. This is the other thing: the moments where my instinct and Claude's first instinct didn't agree, and what came out of those disagreements. The brief asked for "key dialogues, especially where the human's judgement differs from the AI's suggestions." Six of them, roughly in order.

---

## 1. Asking for the fourth option

The opening message was: *"I want to build a renderer plugin for SketchUp. I'm a beginner in rendering tech and want photorealistic / PBR output, via a Ruby plugin."*

Claude's first reply was a staged learning path: integrate Mitsuba, or PBRT, or Cycles. Maybe later, write a small ray tracer of my own. Estimated work: weeks to months.

That's a fine answer to the question I asked. It wasn't an answer to the question I had. So I gave myself a budget out loud: *"Cap the goal at one day. Simple is fine."*

Claude offered three day-scoped options. A toy Ruby ray tracer. Export to POV-Ray. Export OBJ and let the user open Blender. All three were variations of the same idea: rendering means light simulation, just smaller.

I picked none of them. I asked: *"Can I plug into OpenAI's recent Image model instead?"*

Claude got the trade-offs out fast: "this is AI repaint, not rendering." Geometry will drift. Two generations from the same view will differ. It also mentioned that Veras and LookX exist, which reframed the idea from "weird hack" to "industry-validated category I haven't heard of yet." That part was the unlock. If other people are shipping this, I don't have to invent the category — only my version of it.

The takeaway: the AI's first option set is bounded by how I shape the question. I asked for a renderer; it gave me renderers. The fourth option wasn't on the menu because I hadn't yet stepped back from the noun.

---

## 2. The half-feature I almost shipped

After v0.1 worked, I asked the obvious follow-up: *"Can the AI-generated image be back-applied as materials onto the SketchUp model?"*

Claude could have built this. Instead it laid out three tiers:

1. Sample average color per face from the rendered image. ~30 minutes.
2. Extract texture patches per face. Half a day.
3. Real intrinsic image decomposition with tileable texture synthesis. *"This is a research problem. No commercial product does this."*

It also pointed out that Veras deliberately doesn't try this — it treats the AI render as the deliverable, not as a step toward modeling.

Tier 1 was the trap. Thirty minutes of work, looks impressive in a demo, useless in real work: prompt says "sunset," your whole building turns orange. The feature exists, the feature is wrong, and now I have to explain it on a support thread forever.

I dropped the idea entirely and pivoted to orbit video.

The thing I'd want a junior engineer to take from this: when an AI is enthusiastic about a quick win, push on it. When an AI is laying out costs honestly and ranking something Tier 3, listen. The hard part is telling those two apart, and that's a human's job.

---

## 3. The architecture flip

This is the one that mattered.

We were building the orbit video. Claude offered three approaches:

- **A.** Slideshow style. 8–12 high-quality stills with cross-fades. Simple but choppy.
- **B.** Smooth orbit. 30–60 frames, accept severe flicker. ~$4/video, bad results.
- **C.** Use a video model.

I picked C. Claude then asked which video architecture I wanted: pure image-to-video (model invents the camera path), first/last-frame interpolation, that kind of thing.

I rejected the framing and wrote this:

> *"What I actually want is for the plugin to be like a film camera. The user records a clip of the model being orbited. Then they pick a few frames and use the Image model to render them photorealistically. Then Seedance generates the full video using the rendered frames PLUS the recorded 3D-model video as references."*

Claude's next reply called this "a more sophisticated design than anything I proposed," then verified by searching fal.ai docs in real time that Seedance 2.0's `reference-to-video` endpoint does accept that exact pairing — image references plus a video reference, combined. The architecture became the centerpiece of the project.

What Claude was doing in its first three options was reasoning *within* model categories: text-to-video, image-to-video, video-to-video. It was offering me trade-offs *between* the categories.

What I did was reason *across roles*. The human is good at directing a camera. The AI is good at making pictures look real. So let each do what it's good at, and let the right output land in the right input slot. This is decomposition by role, not by model type, and it's the kind of thing an LLM has trouble retrieving — it isn't a category, it's a shape you have to invent for this specific problem.

Once I described it, Claude recognized it (the research term is *structure-conditioned video generation*) and built it.

Without this message the orbit feature would have been a flickering mess (B) or a beautiful uncontrolled hallucination (image-to-video). With it, it became the differentiator — and in retrospect it's the only thing that justifies shipping this at all instead of telling the user to use Veras.

---

## 4. The provider switch I almost made

Stage 3 was working on fal.ai. I said: *"Can you change fal.ai to OpenRouter's endpoint?"*

A reasonable request. OpenRouter is more popular, my key works for many other things, fewer dashboards is real value.

Claude could have just said yes. It searched OpenRouter's docs and came back with a fact:

> *OpenRouter's video API does not currently support `reference_videos` input. It supports text-to-video and image-to-video, but not the video-to-video reference-conditioning that your design depends on. Switching would force you to abandon the camera-path-control architecture we just built.*

It then offered four options including "stay on fal.ai," "switch and downgrade to image-to-video," "hybrid (OpenAI through OpenRouter, video stays on fal.ai)," and "go fully local."

I never explicitly said "stay on fal.ai." I just stopped pursuing the OpenRouter idea. The plugin shipped on fal.ai.

I had been the one consistently steering toward simpler, cheaper, fewer-moving-parts. This time the simpler thing would have silently destroyed the centerpiece. If Claude had just done what I asked, I'm not sure I'd have caught it before I went to render and the result looked nothing like what I'd built.

The pattern at work — search the spec sheet of what you're about to give up, surface the trade-off, hand the decision back — repeated several more times after this. It's the most consistent thing the collaboration produced.

---

## 5. Three bugs in a row

Not a divergence, but a clean demo of what AI-led debugging actually looks like under pressure.

**Bug 1 — OpenAI 500.** I pasted the error: `type: server_error`, the message itself said retry. Claude didn't just add a retry call. It pointed out that the surrounding code punished me for transient errors: one keyframe failing aborted the whole batch, and I'd already burned the OpenAI credits on the successful ones. The fix shipped both layers — per-request retry with exponential backoff on 5xx/429/network, and per-batch partial-failure tolerance so two of three keyframes is enough for Stage 3 to continue.

**Bug 2 — fal.ai 405 on poll.** I pasted the error. Claude inferred from the failing URL that I was constructing the polling endpoint myself, which meant I was guessing. Fix: use the `status_url` fal had returned in the original submit response. It had been there the whole time; I'd been ignoring it.

**Bug 3 — fal.ai "202 error."** I pasted the error. The body literally said `"status":"IN_PROGRESS"`. Polling was working. My code had treated 202 as a failure case because only 200 was on the success path. One-line fix.

My contribution to all three: paste the error.

The thing worth saying out loud: don't try to "help" the AI debug by guessing causes when it has the full code in context. Pasting beats theorizing.

---

## 6. Defining the history feature

After bug 3, I was annoyed at credit waste. I wrote:

> *"This way every error costs me a Credit. Add history. Otherwise every error wastes Credit."*

Two things happened next.

First, Claude didn't write code. It asked three questions: which stages to persist, whether resume + load-keyframes are both features, and how many history rows to cap at (suggesting 50). When I describe a pain instead of a feature, the right move is to convert pain into spec before anything is written. It's a small move, easy to skip, easy to regret skipping.

Second, on the cap, we disagreed. Claude said 50 on the grounds that disk is plentiful. I said 20 on the grounds that history is for short-term recovery, not a long-term archive — if something is a week old I don't want it staring at me from a list. Claude accepted the override without argument. That's the right division of labor: defaults from the AI, product calls from the human, no friction at the boundary.

---

## What "vibe coding" felt like

It was not "AI types the code while I watch." It was closer to two people in a room, each responsible for the part they're best at:

| The human | The AI |
|---|---|
| Set the budget ("one day") | List feasible options inside it |
| Reject framings that didn't fit the goal | Generate framings broad enough that one would |
| Invent the cross-category architecture | Verify it was supported and implement it |
| Define UX preferences (20-row cap, recording mode A) | Propose defaults and accept overrides |
| Paste errors when things broke | Diagnose them and ship fixes |
| Push for simplification | Push back when simplification damaged the product |
| Define new features by the pain ("waste of credit") | Convert pain to spec via clarifying questions |

The repeated useful pattern: AI offers options, human picks or reframes, AI implements with caveats explicit. Both sides honest about what they didn't know. That's the loop that made one day enough.

---

## Numbers

About one day, end to end. ~2,800 lines of Ruby across 9 modules. Two external APIs (OpenAI image edits, fal.ai queue + storage). Three production bugs found and fixed in the same session (OpenAI 500, fal.ai 405, fal.ai 202). Three architectural pivots (rendering technology, materials rejection, video architecture flip). One provider switch decided and reversed.

---

## What I'd do differently

**Reframe earlier.** The structure-video-plus-style-keyframes architecture would have arrived two messages sooner if I'd resisted the AI's first menu. I picked from it twice before I noticed I shouldn't.

**Add cost tracking on day one.** Credit waste was the pain that produced the history feature. If I'd asked for a cost counter in v0, the urgency to add resilience would have surfaced before I'd burned the runs.

**Test the unhappy path first.** The 500/405/202 cascade only showed up in the final hour. A deliberate failure injection in Stage 3 earlier would have produced the resilience features alongside the original implementation, not as patches after I'd already paid for them.

**Treat "would you like to confirm" as signal.** Claude paused several times to ask scoping questions when I would have preferred it to just write code. Every one of those pauses turned out to be warranted. The few times I waved them off, we redid work.
