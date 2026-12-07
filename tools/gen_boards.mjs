#!/usr/bin/env node
/**
 * Generator for the five maths-board frames - one per world, each made of the
 * material that world's ground is made of (brand/BRAND_SYSTEM.md §8.3: bark,
 * crystal, candy, iron, sky-stone). The materials are the ones
 * tools/gen_tilesets.mjs paints, read from the same theme tokens, so the board
 * a child answers on looks cut from the ground they are standing on.
 *
 * THE CONTRACT, read out of godot/scripts/ui/components/board_face.gd - do not guess:
 *   source     96x96, a nine-slice with a 24px inset on every side
 *   corners    24x24, drawn 1:1 and never scaled
 *   edges      48px long. They TILE along the frame at 1:1; they are not
 *              stretched, so an edge may carry grain, stripes and rivets
 *   centre     48x48 of the theme's `boardBg` and nothing else
 *
 * What follows from it, and is not stylistic:
 *   - The centre is one flat token. The question, the answers and the hint sit
 *     on it, and their contrast is tuned against `boardBg`
 *     (godot/tests/test_theme_roles.gd), so a frame that tinted the face would
 *     quietly change numbers a test believes it is guarding.
 *   - Every edge wraps at 48px. Painters place marks with `mod`, so a seam
 *     cannot be drawn by accident.
 *   - A tiled edge is cut wherever the far corner happens to start. Every
 *     corner therefore ends in an ink joint against the run, the way a
 *     tileset's end cap finishes a run of ground: the cut lands behind a line
 *     that was always going to be there.
 *   - The frame is 16px deep (2 ink, 12 material, 1 ink, 1 cast shadow). The
 *     board pads its content 26-28px, so the frame never touches a word.
 *   - Geometry is identical in all five worlds: same depths, same corner
 *     block, same joint. Only the material differs. Skin changes, geometry
 *     never does.
 *
 * Colour: every colour is a declared token of the world's theme file, or a mix
 * of two of them. There is not one hex literal in this file.
 *
 *   node tools/gen_boards.mjs            # writes the five frames + registry
 *   node tools/gen_boards.mjs --check    # verify on-disk files are current
 */
import sharp from 'sharp';
import { readFile, writeFile, mkdir } from 'fs/promises';
import { existsSync } from 'fs';

const SRC = 96;          // source size, both axes
const INSET = 24;        // nine-slice margin; math_challenge/board_texture_inset
const RUN = SRC - INSET * 2;   // 48: the length of edge that tiles
const INK_W = 2;         // outer ink line
const BAND = 12;         // material depth
const DEPTH = INK_W + BAND;    // 14: where the inner ink line sits
const BLOCK = 18;        // the corner block, measured from the outer corner
const BLOCK_C = 9;       // its centre, on both axes

const OUT_DIR = 'godot/assets/sprites/ui/board';
const REGISTRY = 'godot/data/registries/sprite_registry.json';
const SPEC = 'godot/data/registries/sprite_spec.json';
const UI_TUNING = 'godot/data/tuning/ui_tuning.json';
const SPRITE_CLASS = 'board_frame';

// ── colour ──────────────────────────────────────────────────────────────────

const hex = (h) => {
    const t = h.replace('#', '');
    return [0, 2, 4].map(i => parseInt(t.slice(i, i + 2), 16));
};

const mix = (a, b, t) => a.map((v, i) => Math.max(0, Math.min(255, Math.round(v + (b[i] - v) * t))));

/** Token reader. `tok('boardBg')`, or `tok('boardBg', 'ink_world', 0.3)` for a mix. */
const tokens = (palette) => (a, b = null, t = 0) => {
    for (const name of [a, b]) {
        if (name !== null && !palette[name]) throw new Error(`theme has no token "${name}"`);
    }
    return b === null ? hex(palette[a]) : mix(hex(palette[a]), hex(palette[b]), t);
};

// ── determinism ─────────────────────────────────────────────────────────────
// No Math.random anywhere: a regenerated frame must be byte-identical, or every
// run of this tool shows up as a meaningless diff.

function hash(x, y, salt = 0) {
    let h = (x * 374761393 + y * 668265263 + salt * 2246822519) | 0;
    h = (h ^ (h >>> 13)) * 1274126177 | 0;
    return ((h ^ (h >>> 16)) >>> 0) / 4294967295;
}

function rng(seed) {
    let a = seed >>> 0;
    return () => {
        a = (a + 0x6D2B79F5) | 0;
        let t = Math.imul(a ^ (a >>> 15), 1 | a);
        t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
}

const mod = (v, m = RUN) => ((v % m) + m) % m;
const clampIdx = (ramp, i) => ramp[Math.max(0, Math.min(ramp.length - 1, i))];

/** Split one 48px run into pieces of `min..max` px. Used for streaks, facets, blocks. */
function partition(seed, min, max, total = RUN) {
    const r = rng(seed);
    const out = [];
    let left = total;
    while (left > 0) {
        let w = min + Math.floor(r() * (max - min + 1));
        if (left - w < min) w = left;
        out.push(w);
        left -= w;
    }
    return out;
}

/** Which piece of a partition column `u` falls in, and how far into it. */
function pieceAt(widths, u) {
    let start = 0;
    for (let i = 0; i < widths.length; i++) {
        if (u < start + widths[i]) return { i, into: u - start, width: widths[i] };
        start += widths[i];
    }
    return { i: widths.length - 1, into: 0, width: widths[widths.length - 1] };
}

// ── the five materials ──────────────────────────────────────────────────────
//
// A painter answers three questions and owns nothing else:
//
//   run(C, u, h, e)     one pixel of the 12px band. `u` runs along the frame
//                       and wraps at 48; `h` is 0 on the lit side of the band
//                       (up on the top and bottom edges, left on the sides).
//                       `e.t` is depth from the outside, `e.side` which edge.
//   block(C, sx, sy)    one pixel of the 18px corner block, as an offset from
//                       its centre in screen directions (-x left, -y up), so a
//                       highlight is top-left in all four corners. `undefined`
//                       leaves the pixel to the block's fill.
//   collar(C, i, h)     the 5px between the block and the joint.
//
// `rounded` clips the outer corner of the silhouette; 0 is square.

const emberwood = {
    // A frame of logs lashed at the corners. The same soil-brown ramp the
    // tileset digs its ground from, with the surface's moss along the top.
    rounded: 9,
    colours(tok) {
        return {
            ink: tok('ink_world'),
            bark: [
                tok('secondary', 'light', 0.28),
                tok('secondary'),
                tok('ground_shadow'),
                tok('boardBg', 'boardBorder', 0.5),
                tok('boardBorder'),
                tok('boardBorder', 'ink_world', 0.45),
            ],
            heart: tok('secondary', 'light', 0.5),
            ring: tok('secondary'),
            moss: tok('primary'),
            mossHi: tok('ground_lit'),
            mossSh: tok('mid'),
            rope: tok('light', 'secondary', 0.35),
            ropeSh: tok('secondary', 'boardBorder', 0.3),
            fill: tok('boardBorder', 'ink_world', 0.45),
        };
    },
    run(C, u, h, e) {
        // Moss sits on the log a child would see from above: the top one only.
        if (e.side === 'top' && h <= 1) {
            for (const [at, w] of [[4, 5], [17, 7], [31, 3], [39, 6]]) {
                const into = mod(u - at);
                if (into >= w) continue;
                if (h === 0) return into % 3 === 1 ? C.mossHi : C.moss;
                if (into > 0 && into < w - 1 && into % 2 === 0) return C.mossSh;
            }
        }
        // Bark: long streaks running the length of the log, lit from above.
        // No knots. A run repeats every 48px, and one mark unlike its
        // neighbours prints as a row of ten of them across the board.
        const base = [0, 1, 2, 3, 2, 3, 3, 2, 3, 4, 4, 5][h];
        if (h === 0 || h === 11) return C.bark[base];
        const streak = pieceAt(partition(71 + h * 13, 5, 11), mod(u + h * 7));
        const r = hash(streak.i, h, 5);
        if (h >= 2 && h <= 9 && r < 0.22 && streak.into > 0) return C.bark[5];
        return clampIdx(C.bark, base + (r > 0.72 ? -1 : r > 0.55 ? 1 : 0));
    },
    block(C, sx, sy) {
        // The cut end of a log: growth rings.
        const d = Math.hypot(sx, sy);
        if (d > 9.2) return undefined;
        if (d > 7.4) return C.ink;
        if (d > 6.2) return C.bark[4];
        if (d < 1.2) return C.bark[2];
        return (d > 2.6 && d <= 3.6) || (d > 4.8 && d <= 5.6) ? C.ring : C.heart;
    },
    collar(C, i, h) {
        // Rope lashing, twisted.
        if (h === 0) return C.rope;
        return (i + h) % 3 === 0 ? C.ropeSh : C.rope;
    },
};

const prism_hollow = {
    // Cut crystal: the tileset's basalt facets in the theme's own violets, a
    // dim cyan seam against the face, one clear gem at each corner.
    rounded: 0,
    chamfer: 7,
    colours(tok) {
        return {
            ink: tok('ink_world'),
            rock: [
                tok('ground_lit', 'paper', 0.11),
                tok('ground_lit'),
                tok('ground_lit', 'mid', 0.5),
                tok('mid'),
                tok('mid', 'primary', 0.5),
                tok('primary'),
            ],
            glow: tok('ground_lit', 'accent', 0.34),
            seam: tok('accent', 'ground_shadow', 0.5),
            gem: [
                tok('enemy_pop', 'paper', 0.45),
                tok('enemy_pop'),
                tok('accent'),
                tok('accent', 'ground_shadow', 0.35),
                tok('accent', 'ground_shadow', 0.6),
            ],
            spark: tok('paper'),
            fill: tok('primary', 'ground_shadow', 0.5),
        };
    },
    run(C, u, h, e) {
        // The seam the tileset lights its cracks with, drawn once: against the face.
        if (e.t === BAND - 1) return C.seam;
        // Facets: slanted cuts, each a flat tone with a ridge across it.
        const widths = partition(211, 8, 14);
        let start = 0, facet = widths.length - 1, onCut = false;
        for (let i = 0; i < widths.length; i++) {
            const lean = Math.round((i % 2 ? 1 : -1) * (h - 5.5) / 2);
            const cut = start + lean;
            for (const at of [cut, cut + RUN, cut - RUN]) {
                if (u === at) onCut = true;
            }
            if (u >= cut) facet = i;
            start += widths[i];
        }
        if (onCut) return C.rock[5];
        if (h === 0) return C.glow;
        const tone = 1 + Math.floor(hash(facet, 3, 9) * 3);
        const ridge = 4 + (facet % 2) * 2;
        if (h === 1 && hash(facet, 1, 4) < 0.4) return C.rock[0];
        return clampIdx(C.rock, tone + (h > ridge ? 1 : 0) + (h >= 10 ? 1 : 0));
    },
    block(C, sx, sy) {
        // A table-cut gem.
        const ax = Math.abs(sx), ay = Math.abs(sy);
        const d = Math.max(ax, ay, (ax + ay) * 0.72);
        if (d > 8) return undefined;
        if (d > 6.6) return C.ink;
        if (sx === -2 && sy === -2) return C.spark;
        if (ax <= 2 && ay <= 2) return C.gem[0];
        if (ay >= ax) return sy < 0 ? C.gem[1] : C.gem[4];
        return sx < 0 ? C.gem[2] : C.gem[3];
    },
    collar(C, i, h, e) {
        if (e.t === BAND - 1) return C.seam;
        if (h === 0) return C.glow;
        return clampIdx(C.rock, (i < 2 ? 1 : 2) + (h > 5 ? 1 : 0));
    },
};

const sugarstorm = {
    // A candy-cane frame in the tileset's icing pinks, a peppermint at each
    // corner in a foil wrapper the colour of the boardwalk's bulbs.
    rounded: 9,
    colours(tok) {
        return {
            ink: tok('ink_world'),
            // The stripe pair is two pinks, not pink on white: a full-contrast
            // cane running round the whole board was the loudest thing on the
            // screen, and the loudest thing has to be the question.
            cream: [
                tok('ground_lit'),
                tok('ground_shadow', 'ground_lit', 0.55),
                tok('ground_shadow', 'ground_lit', 0.25),
            ],
            pink: [
                tok('ground_shadow', 'ground_lit', 0.3),
                tok('ground_shadow', 'primary', 0.35),
                tok('primary'),
            ],
            gloss: tok('paper'),
            foil: [tok('accent', 'paper', 0.45), tok('accent'), tok('accent', 'boardBg', 0.45)],
            fill: tok('boardBg', 'deep', 0.55),
        };
    },
    shade(h) { return h === 1 || h === 2 ? 0 : h >= 9 ? 2 : 1; },
    run(C, u, h, e) {
        // Wide stripes: six on, six off. Narrow ones flicker beside a question.
        const stripe = mod(u + e.t, 12) < 6 ? C.cream : C.pink;
        return stripe[this.shade(h)];
    },
    block(C, sx, sy) {
        // A peppermint swirl.
        const d = Math.hypot(sx, sy);
        if (d > 9.2) return undefined;
        if (d > 7.4) return C.ink;
        if (sx >= -4 && sx <= -3 && sy >= -4 && sy <= -3) return C.gloss;
        const turn = Math.atan2(sy, sx) + d * 0.22;
        const wedge = mod(Math.floor(turn / (Math.PI / 3)), 2) === 0;
        if (d < 1.5) return C.pink[2];
        return wedge ? C.cream[d > 6 ? 2 : 1] : C.pink[d > 6 ? 2 : 1];
    },
    collar(C, i, h) {
        if (i === 0 || i === 4) return C.foil[2];
        return C.foil[this.shade(h)];
    },
};

const geyserworks = {
    // Riveted plate, the tileset's iron: a bevel along the lit edge, two
    // rivets to a plate, and a little of its rust under one of them.
    rounded: 0,
    chamfer: 4,
    colours(tok) {
        return {
            ink: tok('ink_world'),
            spec: tok('enemy_pop'),
            bevel: tok('buttonBg', 'enemy_pop', 0.45),
            iron: [
                tok('buttonBg', 'enemy_pop', 0.17),
                tok('buttonBg'),
                tok('ground_lit'),
                tok('ground_lit', 'ink_world', 0.4),
            ],
            rust: tok('primary', 'sky_bottom', 0.25),
            lamp: tok('accent'),
            fill: tok('buttonBg', 'enemy_pop', 0.17),
        };
    },
    rivet(C, dx, dy) {
        // 3x3 with its own highlight and the shadow it throws down-right.
        if (dx >= 0 && dx <= 2 && dy >= 0 && dy <= 2) return dx === 0 && dy === 0 ? C.spec : C.bevel;
        if ((dx === 3 && dy >= 1 && dy <= 3) || (dy === 3 && dx >= 1 && dx <= 3)) return C.iron[3];
        return null;
    },
    run(C, u, h) {
        if (u === 0) return C.iron[3];                       // plate seam
        if (u === 1 && h > 0 && h < 10) return C.bevel;
        for (const at of [11, 35]) {
            const r = this.rivet(C, u - at, h - 4);
            if (r) return r;
        }
        if (h === 0) return C.bevel;
        if (h === 11) return C.iron[3];
        if (h >= 9) return C.iron[2];
        // Rust weeping from one rivet in two, and nowhere else.
        if (u >= 35 && u <= 36 && h >= 8) return C.rust;
        if (hash(u, h, 31) < 0.05) return C.iron[2];
        return h === 1 ? C.iron[0] : C.iron[1];
    },
    block(C, sx, sy) {
        // A corner plate with one bolt and a pilot lamp's worth of heat in it.
        const d = Math.hypot(sx, sy);
        if (d <= 1.2) return C.lamp;
        if (d <= 3.6) return sx + sy <= -3 ? C.spec : C.bevel;
        if (d <= 4.7) return C.iron[3];
        const far = BLOCK_C - INK_W;
        if (sx === -far || sy === -far) return C.bevel;
        if (sx === far || sy === far) return C.iron[2];
        return undefined;
    },
    collar(C, i, h) {
        if (h === 0) return C.bevel;
        if (h === 11) return C.iron[3];
        const r = this.rivet(C, i - 1, h - 4);
        return r || (h >= 9 ? C.iron[2] : C.iron[1]);
    },
};

const aurora_spire = {
    // Dressed sky-stone, the tileset's pale blocks kept to their mid tones so
    // the frame does not outshine the question, with the aurora's green along
    // the top and a lit rune in each cornerstone.
    rounded: 0,
    step: 3,
    colours(tok) {
        return {
            ink: tok('ink_world'),
            stone: [
                tok('ground_lit'),
                tok('ground_lit', 'ground_shadow', 0.5),
                tok('ground_shadow'),
                tok('ground_shadow', 'mid', 0.28),
                tok('mid', 'ground_shadow', 0.28),
                tok('mid'),
                tok('mid', 'far', 0.5),
            ],
            turf: [
                tok('accent', 'mid', 0.15),
                tok('accent', 'mid', 0.42),
                tok('accent', 'far', 0.64),
            ],
            rune: [tok('focus'), tok('accent'), tok('accent', 'far', 0.64)],
            violet: tok('light'),
            fill: tok('ground_lit', 'ground_shadow', 0.5),
        };
    },
    run(C, u, h, e) {
        if (e.side === 'top') {
            // The tileset's turf, hanging over the lip in uneven tufts.
            if (h === 0) return C.turf[0];
            const tuft = pieceAt(partition(97, 2, 5), u);
            if (h === 1 && tuft.i % 2 === 0) return C.turf[1];
            if (h === 2 && tuft.i % 4 === 0 && tuft.into > 0) return C.turf[2];
        }
        // One course of blocks, joints where the mason left them.
        const blk = pieceAt(partition(149, 10, 16), u);
        if (blk.into === 0) return C.stone[5];
        const tone = 2 + Math.floor(hash(blk.i, 7, 3) * 2);
        if (h === 0 || blk.into === 1) return C.stone[tone - 1];
        if (h === 11) return C.stone[tone + 2];
        if (h === 10) return C.stone[tone + 1];
        if (hash(u, h, 12) < 0.05) return C.stone[tone + 1];
        return C.stone[tone];
    },
    block(C, sx, sy) {
        // The cornerstone, and the rune cut into it.
        const m = Math.abs(sx) + Math.abs(sy);
        if (m <= 1) return C.rune[0];
        if (m <= 3) return sx === 0 && sy === 2 ? C.violet : C.rune[1];
        if (m === 4) return C.rune[2];
        if (m === 5) return C.stone[5];
        const far = BLOCK_C - INK_W;
        if (sx === -far || sy === -far) return C.stone[0];
        if (sx === far || sy === far) return C.stone[3];
        return undefined;
    },
    collar(C, i, h) {
        if (h === 0 || i === 0) return C.stone[1];
        if (h === 11) return C.stone[4];
        return C.stone[h === 10 ? 3 : 2];
    },
};

const WORLDS = [
    { id: 'emberwood', painter: emberwood },
    { id: 'prism_hollow', painter: prism_hollow },
    { id: 'sugarstorm', painter: sugarstorm },
    { id: 'geyserworks', painter: geyserworks },
    { id: 'aurora_spire', painter: aurora_spire },
];

// ── the frame every world shares ────────────────────────────────────────────

/** Is (a, b) - measured in from an outer corner - part of the board at all? */
function inside(painter, a, b) {
    if (a < 0 || b < 0) return false;
    if (painter.rounded && a < painter.rounded && b < painter.rounded) {
        return Math.hypot(a - painter.rounded, b - painter.rounded) <= painter.rounded + 0.2;
    }
    if (painter.chamfer && a + b < painter.chamfer) return false;
    if (painter.step && a < painter.step && b < painter.step) return false;
    return true;
}

/** Within the ink line's width of the silhouette's edge. */
function onOutline(painter, a, b) {
    for (let i = 0; i <= INK_W; i++) for (let j = 0; j <= INK_W - i; j++) {
        if (!inside(painter, a - i, b - j)) return true;
    }
    return false;
}

/** Depth `v` from the outside, on an edge: ink, material, ink, shadow, face. */
function edgePixel(painter, C, face, shade, u, v, side) {
    const lit = side === 'top' || side === 'left';
    if (v < INK_W) return C.ink;
    if (v < DEPTH) {
        const t = v - INK_W;
        return painter.run(C, mod(u), lit ? t : BAND - 1 - t, { t, side });
    }
    if (v === DEPTH) return C.ink;
    // The frame stands proud of the face and is lit from the top-left, so only
    // the top and left edges throw a shadow onto it.
    if (v === DEPTH + 1 && lit) return shade;
    return face;
}

function cornerPixel(painter, C, face, shade, a, b, top, left) {
    if (!inside(painter, a, b)) return null;
    if (onOutline(painter, a, b)) return C.ink;
    if (a < BLOCK && b < BLOCK) {
        const c = painter.block(C, left ? a - BLOCK_C : BLOCK_C - a, top ? b - BLOCK_C : BLOCK_C - b);
        if (c !== undefined) return c;
        if (a === BLOCK - 1 || b === BLOCK - 1) return C.ink;
        return C.fill;
    }
    // The collar: the last few pixels of each arm, ending in the joint the
    // tiled run is cut against.
    const alongX = a >= BLOCK;
    const v = alongX ? b : a;
    if (v > DEPTH + 1 || (!alongX && b < BLOCK)) return face;
    const side = alongX ? (top ? 'top' : 'bottom') : (left ? 'left' : 'right');
    const lit = side === 'top' || side === 'left';
    if (v < INK_W || v === DEPTH) return C.ink;
    if (v === DEPTH + 1) return lit ? shade : face;
    const i = (alongX ? a : b) - BLOCK;
    if (i === INSET - BLOCK - 1) return C.ink;
    const t = v - INK_W;
    return painter.collar(C, i, lit ? t : BAND - 1 - t, { t, side });
}

function paint(painter, C, face, shade) {
    const px = new Array(SRC * SRC).fill(null);
    for (let y = 0; y < SRC; y++) for (let x = 0; x < SRC; x++) {
        const left = x < SRC / 2, top = y < SRC / 2;
        const a = left ? x : SRC - 1 - x;
        const b = top ? y : SRC - 1 - y;
        let c;
        if (a < INSET && b < INSET) c = cornerPixel(painter, C, face, shade, a, b, top, left);
        else if (b < INSET) c = edgePixel(painter, C, face, shade, x - INSET, b, top ? 'top' : 'bottom');
        else if (a < INSET) c = edgePixel(painter, C, face, shade, y - INSET, a, left ? 'left' : 'right');
        else c = face;
        px[y * SRC + x] = c;
    }
    return px;
}

/** The properties the runtime depends on. A frame that fails one is not written. */
function assertContract(id, px, face) {
    const at = (x, y) => px[y * SRC + x];
    const same = (p, q) => p !== null && q !== null && p.every((v, i) => v === q[i]);
    for (let y = INSET; y < SRC - INSET; y++) for (let x = INSET; x < SRC - INSET; x++) {
        if (!same(at(x, y), face)) throw new Error(`${id}: centre patch is not flat boardBg at ${x},${y}`);
    }
    // Opaque everywhere outside the four corner cells: a hole in an edge would
    // tile into a row of holes.
    for (let y = 0; y < SRC; y++) for (let x = 0; x < SRC; x++) {
        const corner = (x < INSET || x >= SRC - INSET) && (y < INSET || y >= SRC - INSET);
        if (!corner && at(x, y) === null) throw new Error(`${id}: transparent edge pixel at ${x},${y}`);
    }
}

async function build() {
    // The inset is the runtime's number. If someone tunes it, these frames are
    // sliced in the wrong place, and that should be loud here rather than
    // discovered as a smeared corner.
    const tuned = JSON.parse(await readFile(UI_TUNING, 'utf8')).math_challenge?.board_texture_inset;
    if (tuned !== undefined && tuned !== INSET) {
        throw new Error(`${UI_TUNING} sets board_texture_inset ${tuned}; these frames are drawn for ${INSET}`);
    }
    const spec = JSON.parse(await readFile(SPEC, 'utf8')).classes[SPRITE_CLASS];
    if (!spec || spec.frameWidth !== SRC || spec.frameHeight !== SRC) {
        throw new Error(`${SPEC} must define class "${SPRITE_CLASS}" at ${SRC}x${SRC}`);
    }

    const check = process.argv.includes('--check');
    const wanted = {};
    for (const w of WORLDS) {
        const theme = JSON.parse(await readFile(`godot/data/themes/theme_${w.id}.json`, 'utf8'));
        const tok = tokens(theme.palette);
        const C = w.painter.colours(tok);
        const face = tok('boardBg');
        const shade = tok('boardBg', 'ink_world', 0.4);
        const px = paint(w.painter, C, face, shade);
        assertContract(w.id, px, face);

        const data = Buffer.alloc(SRC * SRC * 4, 0);
        px.forEach((c, i) => {
            if (c === null) return;
            data[i * 4] = c[0]; data[i * 4 + 1] = c[1]; data[i * 4 + 2] = c[2]; data[i * 4 + 3] = 255;
        });
        // Truecolour, not an indexed palette: sharp's palette mode quantises,
        // and a quantiser is free to nudge a token by a level or two.
        const png = await sharp(data, { raw: { width: SRC, height: SRC, channels: 4 } })
            .png({ compressionLevel: 9, palette: false }).toBuffer();
        const file = `board-${w.id}-9slice.png`;
        const path = `${OUT_DIR}/${file}`;
        if (check) {
            const current = existsSync(path) ? await readFile(path) : Buffer.alloc(0);
            if (!current.equals(png)) {
                console.error(`\n${path} is stale. Run: node tools/gen_boards.mjs`);
                process.exit(1);
            }
        } else {
            if (!existsSync(OUT_DIR)) await mkdir(OUT_DIR, { recursive: true });
            await writeFile(path, png);
        }

        // The key is the one the theme file already declares, so the theme is
        // what decides which frame a world wears - not this tool.
        const key = theme.mathBoard?.frameSprite;
        if (!key) throw new Error(`theme_${w.id}.json declares no mathBoard.frameSprite`);
        wanted[key] = {
            class: SPRITE_CLASS,
            path: `assets/sprites/ui/board/${file}`,
            frames: 1,
            fps: 0,
            loop: false,
            anim: 'idle',
        };
        console.log(`  ${file}  ${png.length} bytes`);
    }
    return wanted;
}

const wanted = await build();

// The registry is shared with every other sprite in the game, so it is only
// rewritten when one of this tool's entries is missing or different - a normal
// regeneration leaves the file untouched, byte for byte.
const source = await readFile(REGISTRY, 'utf8');
const registry = JSON.parse(source);
let changed = 0;
for (const [key, entry] of Object.entries(wanted)) {
    if (JSON.stringify(registry.sprites[key]) !== JSON.stringify(entry)) { registry.sprites[key] = entry; changed++; }
}
if (process.argv.includes('--check')) {
    if (changed) {
        console.error(`\n${REGISTRY} is missing ${changed} board frame(s). Run: node tools/gen_boards.mjs`);
        process.exit(1);
    }
    console.log('\nboard frames and registry are current');
} else if (changed) {
    // Whatever indent the file already uses, so the diff is the entries and nothing else.
    const indent = (/^([ \t]+)"/m.exec(source) || [null, '  '])[1];
    await writeFile(REGISTRY, JSON.stringify(registry, null, indent) + '\n');
    console.log(`\nregistered ${changed} frame(s) in ${REGISTRY}`);
} else {
    console.log(`\nregistry already lists all ${Object.keys(wanted).length} frames - not rewritten`);
}
