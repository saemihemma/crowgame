# Crowgame art/refactor research and recovery checkpoint

Status: Supportive
Authority: Owner-requested production record. PRODUCT.md, current runtime contracts and the existing art direction remain authoritative.

Recorded 2026-12-03. Baseline main: `8977c3dc74a868fbed054a63e9ee97dbd938b581`.
Working branch: `codex/crowgame-art-and-feel`.

## Current recovery state — 2026-12-07

The implementation and rebuilt browser export were **not pushed**. A remote
comparison against baseline confirms this branch changes only this recovery file;
main remains at the original baseline.

Automated workspace maintenance removed the previous local checkout, including
its Git objects, source edits, generated runtime art and verification files.
The workspace is available again, but `crowgame/` is absent. A recovery search
found no code archive or source manifest in saved files; the two general-model
concept image versions remain available.

Remote checks also confirmed:
- implementation tree `687383dfa3b22204f28b6161c9c333fef3e561d6`: 404 Not Found;
- local commit `b0a97cd`: 422 No commit found;
- no implementation commit exists after the previously recorded remote
  checkpoint `5127972487c1e9737b567743359a2ed66872abb9`.

The older sections below are a historical record, not evidence that the local
files can still be restored by reconnecting. Their test results describe the
lost implementation; any reconstruction requires fresh verification. Re-cloning
GitHub recovers the baseline and these notes, not the missing 131-file change.

## Historical delivery state — 2026-12-03

The execution environment became unavailable during final integration and Git upload.
This document preserves decisions, research, work locations and observed verification.
**It does not mean the implementation or the rebuilt browser game has been pushed.**
At this checkpoint, the remote branch contains the baseline plus this record.
No merge or deployment was performed. The interrupted first image-blob upload was
checked by its expected SHA and GitHub returned 404; do not assume it was saved.

The working files were in:
`/workspace/scratch/5925cce4ace8/crowgame`.

Restore access to that existing workspace before rebuilding or reconstructing work.
Do not restart from the old Phaser design: this repository is now Godot 4.3 /
GDScript, with a TypeScript parity oracle and Node API.


## Latest resume checkpoint — 2026-12-03

The workspace became available again, all prior edits survived, and the remote
recovery commit was fast-forwarded into the local branch. The implementation was
then saved in local commit
`b0a97cd` (`Improve world art, crow animation, gameplay reliability and asset tooling`),
131 files changed. Its tree is `687383dfa3b22204f28b6161c9c333fef3e561d6`.

**The workspace disconnected a second time before implementation upload and final
browser acceptance completed. The remote branch still contains recovery records,
not the implementation.**

Observed work during the restored session:

- The obsolete Sugarstorm palette waiver and completed air-pose/board-frame
  roadmap entries were removed before local commit b0a97cd.
- Full pinned Godot gate: 405 test methods passed across 56 suites; six of seven
  integration probes passed. The shooting probe found a real regression.
- Gumsnap's 32x32 hostile contact box sat below the unchanged laser path. The
  fix adds a separate 32x48 player-projectile target inside the visible
  body/crown envelope. Hostile contact remains 32x32; muzzle, weapon speed,
  rewards, placements and enemy motion remain unchanged.
- After that correction: all 406 unit test methods passed across 56 suites;
  no SCRIPT ERROR. Focused real ShootProbe passed with coins 0 to 2.
- The three corrected files are still uncommitted after b0a97cd:
  `godot/scripts/entities/enemy_art.gd`,
  `godot/data/registries/sprite_registry.json`,
  `godot/tests/test_enemy_art.gd`.
- The new regression checks the projectile target against actual opaque art
  bounds, unchanged hostile contact, and projectile-only collision flags.
- Asset and hardcode guards and git diff --check passed. The original full
  gate log intentionally retains its discovered shooting failure; the separate
  focused rerun records the correction. Existing documented asset/engine warnings
  and one existing vacuous-test notice remain.
- Final representative CPU probes were 2.721 ms density / 7.000 ms combat,
  below the existing 12 ms compute budget. Combat exercised spitter, poison,
  puddle and laser. These are headless CPU measurements, not rendered FPS.
- Independent code review found no blocker in effect ownership, capture
  staging or collision lifetime; the Gumsnap correction was separately reviewed.
- Shardling is a registered unused asset. Prism maps contain no enemies.
  Its future combat interaction needs a separate decision before placement.
- A fresh five-world tablet review export/capture was launched. The command
  exited before disconnection, but its output/result could not be read.
  Do not claim this capture run passed without inspecting the retained log.
- Chromium was re-extracted to /tmp/chromium; it may need re-extraction again
  after workspace recreation.

Additional retained files beneath `/workspace/scratch/5925cce4ace8/`:

- `verification/final-godot.log` — full run, including the discovered shooting failure.
- `verification/final-shoot.log` — corrected real shooting probe.
- `verification/final-shoot-unit.log` — 406-method unit rerun.
- `verification/final-worlds-run.log` and `verification/final-worlds/`
  — final capture attempt; result not yet inspected.
- `verification/git-source-manifest.json` — upload manifest for b0a97cd only;
  regenerate it after the three-file correction and latest remote checkpoint.

GitHub persistence observations:

- The small runtime Gumsnap PNG blob upload succeeded with SHA
  `1b691eb949215707082719ef344e778e237b1410`; it is not yet attached to a commit.
- The concept image blob expected at
  `ece5d7bf2db81f76cdf8a795359ef6863afc1fc6` was checked after the second
  interruption and returned 404. Do not assume the larger upload or subsequent
  mutations completed.
- Fetch the latest remote branch before resuming. Keep local b0a97cd and the
  three-file correction; integrate this updated record without discarding them.

Resume with persistence, final visual acceptance, shipped export/fingerprint,
exported-browser smoke and a verified draft PR. No production merge or deployment
has occurred.

## Product decisions

- Preserve Hörmann: bright, brave, kind, child-first maths platforming.
- The pasted metroidvania/custom-WebGL prompt is inspiration for quality, not
  authorization to change the genre, engine, art identity or learner model.
- Preserve the crow's dark corvid silhouette, scarlet mask and asymmetric crest.
- Owner explicitly approved both improving existing art and adding planned art.
- Keep one owl / one question; mistakes do not cost health, coins or streak.
- Current level specifications outrank stale five-level art-bible counts.
- In particular, current Sugarstorm acts 07–09 contain nine damaging patrols.
  The Gumsnap art variant preserves that behavior. A harmless bounce character
  is an older proposed design, not an implemented feature.
- Prism acts 04–06 have no enemies; registering Shardling art does not add early combat.
- No paid generations, subscriptions or credit purchases were made.

## Art-tool research: use different tools for different jobs

These are capability-based recommendations, not a paid side-by-side visual benchmark.

| Tool | Recommended role | Verified controls | Limits |
| --- | --- | --- | --- |
| PixelLab | First candidate for reference-locked native sprites and short cycles | New text animation keeps input frame 1 and supports 4–16 even frames. Pro adds side-scroller/east controls and a whole-clip palette option. | New and Pro have different feature/cost contracts; foot registration and identity still require review. No connected account/API token was available. |
| Ludo Ignis Pixel | Animation challenger, especially approved key poses | Current MCP supports keyframe animation; True Size `frame_size: -9` and `crop: false` avoid per-frame recropping. | No exact generator palette control. Export size is not proof of native generation. Creature motion should not use humanoid presets blindly. |
| Retro Diffusion Core/Pro | Native stills, materials, props and tiles; alternative animation candidate | Reference images, exact palettes, alpha, native output, advanced image-driven animation and free cost estimation. | A generated tileset does not automatically match this game's ten live tile roles. Account token required for production API/MCP. |
| RD Flow 64 | Available native64 still trial | Actual 64×64 palette-indexed RGBA, binary transparency, custom palette; an advertised public author Space API was available. | No image-reference or animation input. The shared public quota was exhausted after six still candidates. |
| General image models / fal | Concepts and composition references | Useful for exploring approved silhouettes and world composition. | A large pixel-looking montage is not a registered native64 sprite sheet. The observed fal recommendation was an unsuitable video route, not a verified native atlas endpoint. |

### Current model and price details

- PixelLab New animation documents 64×64 clips of 4, 8 or 16 frames at one
  generation, with no subscription required; this still consumes the applicable
  allowance. Pro documents 16 frames at 64px for ten generations and requires Tier 1.
- PixelLab publishes `https://api.pixellab.ai/mcp`, authenticated with a bearer token.
- Ludo's current model is `ignis-pixel`. Forge / Forge Pixel became legacy on
  2026-11-16 and are scheduled to retire on 2026-12-16. Some website guides still
  recommend Forge; use the current MCP/OpenAPI contract.
- Ludo Ignis Pixel is listed at 1.5 credits/second. A three-second trial is
  4.5 credits. Live public pricing reported Pro $50/month with 1,000 credits as
  the lowest API/MCP/CLI plan; Indie $20 had `api_access: false`.
- Retro Diffusion published Lite $0.05, Core $0.10 and Pro $0.18 per image.
  Advanced animation starts at $0.10; use `check_cost: true` for the chosen style.
- fal was successfully connected. Catalog searches did not verify a native64
  reference-animation endpoint. Its recommendation returned Kling O3 video
  without verified required resolution/output format, and was not submitted.
  The connected account reported limited free models and no paid-generation capacity.
- Plugin discovery returned no PixelLab/Ludo/Retro Diffusion plugin matches.
  This is a discovery result, not proof those services cannot be connected elsewhere.

### Primary sources

1. [PixelLab New animation](https://www.pixellab.ai/docs/tools/animate-with-text-new)
2. [PixelLab Pro animation](https://www.pixellab.ai/docs/tools/animate-with-text-pro)
3. [PixelLab MCP](https://www.pixellab.ai/mcp)
4. [Ludo current release notes](https://ludo.ai/whats-new)
5. [Ludo official MCP repository](https://github.com/Ludo-AI/ludo-mcp)
6. [Ludo pixel-art guide](https://ludo.ai/docs/sprite-generator/pixel-art-sprites)
7. [Ludo live API pricing](https://api.ludo.ai/api/pricing)
8. [Retro Diffusion API guide](https://retrodiffusion.ai/app/guide/api)
9. [RD Flow 64 official model](https://huggingface.co/Retro-Diffusion/rd-flow-64)
10. [Author's public Space](https://huggingface.co/spaces/Astropulse/rd-flow-64)
11. [Advertised public OpenAPI](https://astropulse-rd-flow-64.hf.space/gradio_api/openapi.json)
12. [Author's Space source](https://huggingface.co/spaces/Astropulse/rd-flow-64/blob/main/app.py)
13. [fal Image2Pixel](https://fal.ai/models/fal-ai/image2pixel/api)

## Actual generation evidence

A general image model produced a 4×4 concept atlas. Its edited result was
1254×1254, not divisible into exact64 cells, with 633,229 partially transparent
pixels. It was rejected as runtime art and retained only as a reference.

RD Flow64 public-API trials used fixed seeds, disabled automatic caption expansion
and palettes selected from each existing world. Six outputs across three concepts
were exactly64×64 with alpha only0/255 and zero off-palette colors.
These were alternate still designs, **not animation frames**.

| Selected still | Seed | Integer registration | Fitted body |
| --- | --- | --- | --- |
| Shardling |2719 |(0,+17) |24×20 |
| Gumsnap |3721 |(−2,+7) |32×32 |
| Slagjaw |4724 |(−1,+1) |28×40 |

Every nontransparent source pixel was verified unchanged after the integer
translation; no scaling, recoloring or invented frames. Source PNGs, exact
requests, palettes, hashes and registration evidence were saved in the working
repository under `authoring/refactor-art/`; runtime files under
`godot/assets/sprites/enemies/`.

Gloomgull's request returned an explicit ZeroGPU quota error. Work stopped on
that service; no retries, alternate endpoint or authentication bypass occurred.

An asynchronous question is outstanding: does the owner already have PixelLab,
Retro Diffusion or Ludo access? PixelLab is the first proposed reference-animation
trial. Do not ask for secrets in ordinary chat or assume fal grants these accounts.

## Implemented in the working tree

### Gameplay and correctness

- Fixed jump state being cleared on its own grounded launch. Releasing jump now
  produces a shorter hop; constants were not retuned. Updated the TS golden
  generator/fixture and added independent behavior assertions.
- Whole world suspension during maths/tutorial/death, including safe nested-close order.
- Respawn clears motion/buffer/ladder/squash state. Invulnerability callbacks are
  owned by the player and cannot affect the next level.
- Death beat uses the authored total duration; reduced-motion text stays stationary.
- Spike collision fits the visible lower16px of its32px cell.
- Airborne crow art uses the shipped rise/apex/fall frames by actual vertical velocity.
- Added a native drawn scarlet scarf with facing, hurt color, bounded streak sparks,
  reduced motion, alpha and squash/stretch following.

### Architecture and effects

- `LevelBackdrop` owns/replaces sky, parallax and valley together and handles resize.
- `SpawnFactory` dispatches authored enemy variants; spitters now instantiate their
  actual controller and retain recognizable spitter art.
- Poison recognizes real TileMapLayer terrain and creates its puddle.
- Scene-owned effects banks reuse12 CPU burst nodes and8 labels per coordinate
  space, cap48 particles, and apply reduced-motion density/stationary text.
- Damage uses edge-only feedback, left/right when source position is known.
  Generic muzzle feedback keeps its own policy. Existing alpha cap0.4 and shared
  one-second flash interval remain.
- Static OwlRing icon lookup removes orphan Controls at board/completion call sites.

### Art

-15 native960×576 parallax strips: forest, crystal cave, carnival, foundry,
  floating ruins/aurora. Source: `tools/gen_parallax.mjs`.
- Five96×96 material board frames with24px nine-slice margins and quiet centers.
- Three native64 regional stills; Gumsnap skins the nine existing Sugarstorm
  patrols, Slagjaw the existing Geyser patrol, Shardling is registered but unused
  in enemy-free Prism. Aurora keeps shipped art; spitters stay distinct.
- `EnemyArt` resolves regional visuals and creates unique fitted body/contact
  shapes. Optional one-pixel stance motion does not pretend to be a walk cycle.
- Five terrain sheets were revised to reduce random speckle and strengthen
  material planes. Independent critic accepted the candidate; dimensions,
  all live indices0–9 and every alpha pixel remain unchanged.
  Root's fresh exported-view acceptance is still pending.
- The asset pipeline uses shared crop/registration rather than per-frame
  crop-and-stretch; new `--native-scale` only translates/pads and rejects oversize art.

### Content blockers discovered by the stronger visual review

Corrected three authored placements to existing `owl_teacher_01`, with the same
position/art, one question and one star:

- level03 second clearing owl: [3,4] conflicted with the level[1,2] ceiling.
- level13 first and level15 third clearing owls: [1,1] had no available questions
  in the world's allowed subjects, so the opening lesson could lead to no question.

Maps were regenerated from specs. No learner/ELO/runtime fallback changes.
Details in the local `reports/refactor/OWL_CONTENT_REPAIR.md`.

## Observed verification — scope matters

- Baseline:373 Godot test methods passed, seven integration probes passed.
- Integrated pre-final-refinements checkpoint:403 tests passed,0 failed.
- Subsequent owl content repair:57 focused assertions passed, including real
  lesson-to-question transitions for all three corrected placements.
- Subsequent directional hurt:49 focused assertions passed.
- Ingestion pipeline:9 tests passed.
- TypeScript typecheck and content/localization/pedagogy/lesson/journey gates passed.
- Representative standalone headless CPU compute was4.338ms on level99 and7.942ms
  on combat level12, under the existing12ms threshold. This is not browser FPS.
- Repaired browser smoke positively proved profile creation then level01 entry,
 11 steps, zero console/request errors and zero bars/cropping.
  Omitting name entry now fails despite a clean console.
- Separate review export produced ten real WebGL captures per revision at1180×820.
  The harness was corrected to skip a first-contact lesson and await the actual
  question. Baseline first-owl Aurora failure exposed the content bug; for the
  valid five-world before comparison, existing second owls were used.
- Terrain candidate: all five128×128 alpha masks unchanged; generator and asset
  checks pass. Palette conformity93.5/95.5/91.7/100/99.1 percent by the existing
  checker. Remove Sugarstorm's obsolete waiver only after final acceptance.

The first interruption preceded final integration. The latest resume checkpoint
above supersedes these intermediate test counts and records the subsequently
verified shooting correction; final exported-browser acceptance remains pending.

## Resume checklist

1. Restore the existing workspace; inspect git diff and `reports/refactor/status.md`.
2. Preserve all source/art in a local checkpoint before any further long work.
3. Inspect terrain contact and fresh exported worlds, real boards, regional enemies,
   jump/landing scarf, and reduced-motion states at tablet and desktop dimensions.
4. Remove the obsolete Sugarstorm palette waiver if accepted. Remove completed
   air-pose and board-frame roadmap entries; keep genuine unfinished art work.
5. Run pinned Godot4.3 full source/integration/performance gate without concurrent
   heavy jobs, then content/asset/doc checks. Do not use host Godot4.7.2.
6. Build the shipped `output/web`, validate its source fingerprint and run the
   repaired browser smoke. No real-device Safari or rendered60FPS claim.
7. Upload the actual reviewed changes and web export to this branch, verify remote
   tree equality, then open a draft PR. Do not merge/deploy without the concrete
   final review required by the task.
8. Resolve the sprite-animation account question separately; do not replace
   missing production animation with random still seeds.

## Workspace/tool paths

- Repo: `/workspace/scratch/5925cce4ace8/crowgame`
- Pinned engine: `/workspace/scratch/5925cce4ace8/tooling/Godot_v4.3-stable_linux.x86_64`
- Web templates via `XDG_DATA_HOME=/workspace/scratch/5925cce4ace8/tooling/godot-user`
- Working Chromium: `/tmp/chromium` from isolated @sparticuz/chromium158 package.
- Screens: `verification/baseline-worlds/`, `verification/current-worlds/`,
  `verification/smoke-progress/` under the workspace root.
- Art reviews: `art-review/terrain-before-after.png`, `environments.png`,
  `boards.png`, with exact terrain backups under `art-review/terrain-before/`.
- New capture driver: `godot/tools/web_capture.mjs`; builds a separate copy and
  never changes production output. Use `--owl-index 1` for matching baseline boards.
- TypeScript CLI IPC is blocked here; equivalent gates run with `node --import tsx`.
- Agent-generated Godot4.7 `.gd.uid` sidecars were removed; do not reintroduce them.
