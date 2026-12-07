#!/usr/bin/env node
/**
 * Generator for the five world tilesets.
 *
 * Each world is drawn by its own painter below - a boardwalk and a basalt cave
 * share a geometry contract and nothing else, so there is no common "ramp plus
 * noise" recipe any more. That recipe is what made the first pass read as five
 * recolours of one tile.
 *
 * THE CONTRACT, read out of tools/level_compiler.ts - do not guess at this:
 *   sheet      128x128, 4 columns x 4 rows, 16 tiles of 32px
 *   firstgid   1, so map GID n renders tile index n-1
 *   index 0    ground surface - the top row of a `ground` platform
 *   index 1    ground fill    - everything below a ground platform
 *   index 2    floating platform - a whole `platform`, one tile tall
 *   index 3,4  left / right end of a ground run (a run of 2+ cells)
 *   index 5,6  left / right end of a platform run
 *   index 7-9  scatter marks, placed sparsely on the row ABOVE a surface, in
 *              the non-colliding decoration layer
 *   index 10-15 not placed. Left empty.
 *
 * What follows from it, and is not stylistic:
 *   - 0 and 2 tile seamlessly on x; 1 tiles on both axes. Every painter draws
 *     through a wrapping canvas, so a seam cannot be drawn by accident.
 *   - 0's bottom row hands over to 1's top row. Painters draw the lower part
 *     of a surface with the SAME field function as the fill, in phase.
 *   - 2 is opaque for all 32px: tilemap collision is per-tile, so art thinner
 *     than the tile leaves invisible collision under the visible ledge.
 *   - A cap is the run's own tile with its outer edge finished. It is painted
 *     on top of the finished tile, so its inner edge still meets its neighbour.
 *   - Only the fill has no finished edge. The compiler places no fill-edge
 *     tile, so the wall of a pit below a ground cap is bare fill.
 *
 * Colour: every colour is a declared token of the world's theme file, or a mix
 * of two of them. There is not one hex literal in this file. The palette gate
 * (godot/tests/test_world_palettes.gd) counts a pixel as on-palette within an
 * RGB distance of 32 of a token, so most mixes are kept inside that radius.
 *
 *   node tools/gen_tilesets.mjs            # writes the five sheets + manifest
 *   node tools/gen_tilesets.mjs --check    # verify on-disk files are current
 */
import sharp from 'sharp';
import { readFile, writeFile, mkdir } from 'fs/promises';
import { existsSync } from 'fs';

const TILE = 32;
const COLS = 4;
const ROWS = 4;
const SHEET = TILE * COLS;

// One tree. public/** was a byte-identical duplicate of godot/** kept alive
// only by this generator, and two data trees that nothing syncs is not a backup
// - it is a drift waiting to happen.
const OUT_DIR = 'godot/assets/tilesets';
const MANIFEST = 'godot/data/tilesets/tileset_manifest.json';

// ── colour ──────────────────────────────────────────────────────────────────

const hex = (h) => {
    const t = h.replace('#', '');
    return [0, 2, 4].map(i => parseInt(t.slice(i, i + 2), 16));
};

const mix = (a, b, t) => a.map((v, i) => Math.max(0, Math.min(255, Math.round(v + (b[i] - v) * t))));

/** Token reader. `tok('ground_lit')`, or `tok('ground_lit', 'accent', 0.3)` for a mix. */
const tokens = (palette) => (a, b = null, t = 0) => {
    for (const name of [a, b]) {
        if (name !== null && !palette[name]) throw new Error(`theme has no token "${name}"`);
    }
    return b === null ? hex(palette[a]) : mix(hex(palette[a]), hex(palette[b]), t);
};

// ── determinism ─────────────────────────────────────────────────────────────
// No Math.random anywhere: a regenerated sheet must be byte-identical, or every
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

const mod = (v, m = TILE) => ((v % m) + m) % m;

/** Shortest distance between two columns/rows on a wrapping tile. */
const wrapDelta = (a, b) => {
    const d = mod(a - b);
    return d > TILE / 2 ? d - TILE : d;
};

/**
 * `n` points on the wrapping tile, none closer than `minDist` to another.
 *
 * This is the whole answer to the wallpaper problem. A tile repeats every
 * 32px, and the eye finds that period by locking onto whichever mark is unlike
 * its neighbours. Marks that are alike, and evenly spaced across the seam as
 * well as inside the tile, give it nothing to lock onto. Random placement
 * clusters; clusters are exactly the one-of-a-kind shapes that print as a grid.
 */
function spread(seed, n, minDist, wrapY = true) {
    const r = rng(seed);
    const pts = [];
    for (let tries = 0; pts.length < n && tries < 6000; tries++) {
        const x = Math.floor(r() * TILE), y = Math.floor(r() * TILE);
        const clear = pts.every(([px, py]) => {
            const dx = wrapDelta(x, px);
            const dy = wrapY ? wrapDelta(y, py) : y - py;
            return dx * dx + dy * dy >= minDist * minDist;
        });
        if (clear) pts.push([x, y]);
    }
    return pts;
}

/** Split the 32px row into runs of `min..max` px. Used for blades, teeth, blocks. */
function partition(seed, min, max, total = TILE) {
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

// ── canvas ──────────────────────────────────────────────────────────────────

/**
 * One 32px tile. x wraps unless told otherwise, so a mark drawn across the
 * right edge reappears on the left - seamless by construction, not by care.
 * `null` is transparent. There is no partial alpha: the pixel law has none.
 */
class Tile {
    constructor({ wrapX = true, wrapY = false } = {}) {
        this.wrapX = wrapX;
        this.wrapY = wrapY;
        this.p = new Array(TILE * TILE).fill(null);
    }

    set(x, y, c) {
        if (this.wrapX) x = mod(x); else if (x < 0 || x >= TILE) return;
        if (this.wrapY) y = mod(y); else if (y < 0 || y >= TILE) return;
        this.p[y * TILE + x] = c;
    }

    get(x, y) {
        if (this.wrapX) x = mod(x); else if (x < 0 || x >= TILE) return null;
        if (this.wrapY) y = mod(y); else if (y < 0 || y >= TILE) return null;
        return this.p[y * TILE + x];
    }

    row(y, c, x0 = 0, x1 = TILE - 1) { for (let x = x0; x <= x1; x++) this.set(x, y, c); }
    col(x, c, y0 = 0, y1 = TILE - 1) { for (let y = y0; y <= y1; y++) this.set(x, y, c); }
    rect(x0, y0, w, h, c) { for (let y = y0; y < y0 + h; y++) for (let x = x0; x < x0 + w; x++) this.set(x, y, c); }

    /** Draw rows of a little bitmap. `key` maps characters to colours; ' ' and '.' skip. */
    stamp(x0, y0, rows, key, flip = false) {
        rows.forEach((line, dy) => {
            [...line].forEach((ch, dx) => {
                if (ch === ' ' || ch === '.') return;
                const x = flip ? x0 + (line.length - 1 - dx) : x0 + dx;
                this.set(x, y0 + dy, ch === '_' ? null : key[ch]);
            });
        });
    }
}

/** `i` columns in from whichever side a cap ends on. */
const fromEdge = (side) => (i) => (side === 'left' ? i : TILE - 1 - i);

// ── shared: the end of a ground run ─────────────────────────────────────────

/**
 * Ink the outer column of a cap.
 *
 * A platform cap is a whole object, so its edge is inked top to bottom. A
 * GROUND cap is not: the fill tile under it has no edge at all (the compiler
 * places no fill-edge tile), so a full-height line would stop dead at an
 * arbitrary 32px. On ground the line breaks up over its last rows instead, the
 * way a drawn outline lifts off the page, and the stop reads as a choice.
 */
function inkEdge(t, at, C, taper) {
    const gaps = taper ? [24, 27, 28, 30, 31] : [];
    for (let y = 0; y < TILE; y++) if (!gaps.includes(y)) t.set(at(0), y, C.ink);
}

// ── shared: a soft irregular top line ───────────────────────────────────────

/**
 * Where the top of an organic surface sits, per column: 0, or 1 in a few
 * single-pixel dips between clumps. A dead-straight inked line on top of grass
 * is the strongest "generated" tell there is; a dip every clump is enough to
 * break it without the ledge stopping being flat (BRAND_SYSTEM 5.2).
 */
function tuftedTop(seed, clumps) {
    const top = new Array(TILE).fill(0);
    let x = 0;
    clumps.forEach((w, i) => {
        if (hash(i, 7, seed) > 0.55) top[mod(x)] = 1;
        x += w;
    });
    return top;
}

// ═══ 1 · EMBERWOOD ══════════════════════════════════════════════════════════
/*
 * Grass over earth at dawn. The sun is low and to the right (LEVEL_ART_BIBLE),
 * so every clump carries a pale-gold rim on its right shoulder and a cool
 * shadow row under it. The old grass was `ground_lit` straight from the token,
 * which is a mint: here the lit row is pulled toward the warm `enemy_pop`
 * yellow-green, staying inside the token's tolerance, and the mint only
 * survives as the cool half of a warm/cool pair.
 *
 * Soil is strata, not speckle: two calm value bands with evenly spread flecks
 * one step either side. The old soil used three values at random and was the
 * busiest thing on screen.
 */
const emberwood = {
    colours(tok) {
        return {
            ink: tok('ink_world'),
            rim: tok('light'),
            gHi: tok('ground_lit', 'enemy_pop', 0.82),
            gLit: tok('ground_lit', 'enemy_pop', 0.38),
            gShade: tok('primary'),
            gDeep: tok('mid'),
            gDark: tok('deep'),
            // soil, light to dark
            soil: [
                tok('secondary'),
                tok('ground_shadow'),
                tok('boardBg'),
                tok('boardBg', 'boardBorder', 0.5),
                tok('boardBorder'),
                tok('boardBorder', 'ink_world', 0.45),
            ],
            rootHi: tok('secondary', 'light', 0.28),
            moss: tok('far'),
            bloom: tok('paper'),
        };
    },

    /**
     * Soil value at a cell, as an index into C.soil. The same function draws the
     * fill and the lower half of the surface, in phase, which is what makes the
     * handoff between the two tiles invisible.
     */
    soilField(seed) {
        const dark = spread(seed + 1, 6, 8);
        const light = spread(seed + 2, 7, 7);
        const map = new Int8Array(TILE * TILE);
        const put = (x, y, v) => { map[mod(y) * TILE + mod(x)] = v; };
        // Strata: one broad paler layer per 32 rows, with edges that wander in
        // whole cycles. A continuous layer has no period for the eye to find;
        // the scattered pebbles this replaced printed as a lattice of dots.
        const wave = (x, a, b, p) => Math.round(1.4 * Math.sin((x / TILE) * Math.PI * 2 * a + p)
            + 0.9 * Math.sin((x / TILE) * Math.PI * 2 * b + p * 2.3));
        const tops = [];
        for (let x = 0; x < TILE; x++) {
            const from = this.STRATUM + wave(x, 1, 2, seed);
            const to = this.STRATUM + 14 + wave(x, 2, 1, seed + 4);
            tops.push(from);
            for (let y = 0; y < TILE; y++) {
                const inPale = mod(y - from) < mod(to - from);
                map[y * TILE + x] = inPale ? 0 : 1;
            }
        }
        // Grit, one step either side, lying flat.
        dark.forEach(([x, y], i) => {
            const v = map[mod(y) * TILE + mod(x)] + 1;
            put(x, y, v); put(x + 1, y, v);
            if (i % 2) put(x + 2, y, v);
        });
        light.forEach(([x, y], i) => {
            const v = map[mod(y) * TILE + mod(x)] - 1;
            put(x, y, v);
            if (i % 3 !== 0) put(x + 1, y, v);
        });
        const field = (x, y) => map[mod(y) * TILE + mod(x)];
        field.top = (x) => tops[mod(x)];
        return field;
    },

    /** Row the paler stratum starts on. The surface's topsoil ends here too. */
    STRATUM: 22,

    /** The grass band. Returns, per column, the last grass row. */
    grass(t, C, seed, depth, flat = false) {
        const clumps = partition(seed + 10, 3, 6);
        // A platform keeps a dead-flat top: it must be opaque for all 32px.
        const top = flat ? new Array(TILE).fill(0) : tuftedTop(seed + 11, clumps);
        const teeth = partition(seed + 12, 3, 6);
        const bottom = new Array(TILE).fill(depth);

        // Hanging blades: each tooth is a little downward point of its own depth.
        let x0 = 0;
        teeth.forEach((w, i) => {
            const d = 1 + Math.floor(hash(i, 3, seed) * 4);
            for (let k = 0; k < w; k++) {
                const centre = (w - 1) / 2;
                const fall = Math.round(d * (1 - Math.abs(k - centre) / (centre + 0.5)));
                bottom[mod(x0 + k)] = depth + fall;
            }
            x0 += w;
        });

        // Where each column sits inside its clump, 0 at the left, 1 at the right.
        const across = new Array(TILE).fill(0);
        x0 = 0;
        clumps.forEach((w) => {
            for (let k = 0; k < w; k++) across[mod(x0 + k)] = w === 1 ? 1 : k / (w - 1);
            x0 += w;
        });

        for (let x = 0; x < TILE; x++) {
            const y0 = top[x];
            if (y0 === 1) t.set(x, 0, null);
            t.set(x, y0, C.ink);
            // The shadow row starts lower on the sunny side of a clump.
            const shadeFrom = depth - 3 + Math.round(across[x] * 2);
            for (let y = y0 + 1; y <= bottom[x]; y++) {
                const r = y - y0;
                let c;
                // Light is drawn as strokes down the sunny shoulder of each
                // clump, never sprinkled: sprinkled highlights are noise.
                if (r === 1) c = across[x] > 0.45 ? C.rim : C.gHi;
                else if (r === 2) c = across[x] > 0.55 ? C.gHi : C.gLit;
                else if (y < shadeFrom) c = (across[x] > 0.8 && r <= 4) ? C.gHi : C.gLit;
                else if (y < bottom[x]) c = C.gShade;
                else c = C.gDeep;
                t.set(x, y, c);
            }
            // A blade tip is the darkest green; a flat stretch keeps its shade row.
            if (bottom[x] === depth) t.set(x, bottom[x], C.gDeep);
        }
        return bottom;
    },

    surface(t, C, seed) {
        const field = this.soilField(seed);
        const bottom = this.grass(t, C, seed, 10);
        for (let x = 0; x < TILE; x++) {
            for (let y = bottom[x] + 1; y < TILE; y++) {
                const under = y - bottom[x];
                // Topsoil, one step lighter than anything in the fill, down to
                // where the fill's own pale stratum takes over.
                const v = field(x, y);
                let level = 2 + v;
                if (y < field.top(x)) level = 1 + (v > 1 ? 1 : v < 0 ? -1 : 0);
                // The grass overhang throws a shadow onto the soil beneath it.
                if (under === 1) level = 4;
                else if (under === 2 && hash(x, y, seed + 14) > 0.45) level = 3;
                t.set(x, y, C.soil[Math.max(0, Math.min(5, level))]);
            }
        }
    },

    fill(t, C, seed) {
        const field = this.soilField(seed);
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            t.set(x, y, C.soil[Math.max(0, Math.min(5, 2 + field(x, y)))]);
        }
    },

    /**
     * A floating clod held together by its roots. The root weave is what tells
     * it apart from the ground at a glance: ground has soil under its grass, a
     * platform has pale wood.
     */
    platform(t, C, seed) {
        const field = this.soilField(seed + 100);
        const bottom = this.grass(t, C, seed + 100, 8, true);
        for (let x = 0; x < TILE; x++) {
            for (let y = bottom[x] + 1; y < TILE; y++) {
                const under = y - bottom[x];
                let level = 1 + field(x, y);
                if (under === 1) level = 4;
                t.set(x, y, C.soil[Math.max(0, Math.min(5, level))]);
            }
            for (let y = 17; y <= 30; y++) t.set(x, y, C.soil[y >= 28 ? 5 : y >= 26 ? 4 : 3]);
        }
        // Two root strands, crossing. Whole cycles across the tile, so they join.
        const strand = (phase, cycles, mid, amp) => (x) =>
            mid + Math.round(amp * Math.sin((x / TILE) * Math.PI * 2 * cycles + phase));
        const a = strand(0.4, 1, 20, 1.6);
        const b = strand(2.2, 2, 23, 1.4);
        for (let x = 0; x < TILE; x++) {
            for (const [fn, hi, lo] of [[b, C.soil[0], C.soil[2]], [a, C.rootHi, C.soil[1]]]) {
                const y = fn(x);
                t.set(x, y, hi);
                t.set(x, y + 1, lo);
                t.set(x, y + 2, C.soil[5]);
            }
        }
        // Rootlets trailing off the underside.
        spread(seed + 101, 6, 4, false).forEach(([x], i) => {
            const len = 2 + (i % 3);
            for (let k = 0; k < len; k++) t.set(x + (k > 1 && i % 2 ? 1 : 0), 26 + k, k === 0 ? C.soil[1] : C.soil[2]);
        });
        t.row(TILE - 1, C.ink);
    },

    cap(t, C, side, kind) {
        const at = fromEdge(side);
        const sunny = side === 'right';
        const isGrass = (c) => c === C.gDeep || c === C.gShade || c === C.gLit || c === C.gHi || c === C.rim;
        // Grass droops round the corner: the outer columns hang further.
        [6, 5, 3, 2, 1].forEach((d, i) => {
            const x = at(i);
            let last = 0;
            for (let y = 0; y < 20; y++) if (isGrass(t.get(x, y))) last = y;
            for (let y = last; y <= last + d; y++) t.set(x, y, y === last + d ? C.gDeep : C.gShade);
            t.set(x, last + d + 1, C.soil[4]);
        });
        // The cut face of the earth: lit on the sunward end, shadowed on the
        // other. On ground it stops with the topsoil, where the stratum changes.
        const faceEnd = kind === 'platform' ? TILE - 2 : this.STRATUM - 2;
        for (let y = 2; y <= faceEnd; y++) {
            const inner = t.get(at(1), y);
            if (C.soil.includes(inner) || inner === C.rootHi) {
                t.set(at(1), y, sunny ? C.soil[0] : C.soil[4]);
                if (!sunny) t.set(at(2), y, C.soil[3]);
            } else if (sunny && isGrass(inner) && inner !== C.rim) {
                t.set(at(1), y, C.gHi);
            }
        }
        if (kind === 'platform') {
            // The curled root that ends every Emberwood platform.
            const key = { H: C.rootHi, M: C.soil[0], L: C.soil[1], D: C.soil[5] };
            t.stamp(side === 'left' ? 2 : TILE - 2 - 8, 17, [
                '..HHHH..',
                '.HMMMMH.',
                'HM.DD.MH',
                'HM.HMD.M',
                'ML.DMD.L',
                '.LMDD.ML',
                '..LLLLL.',
                '...DDD..',
            ], key, side === 'right');
        }
        inkEdge(t, at, C, kind !== 'platform');
        if (kind === 'platform') {
            t.set(at(0), TILE - 1, null);
            t.set(at(1), TILE - 1, C.ink);
            t.set(at(0), TILE - 2, C.ink);
        }
        // Round the outer top corner by a pixel.
        t.set(at(0), 0, null); t.set(at(1), 0, null); t.set(at(0), 1, null);
        t.set(at(1), 1, C.ink); t.set(at(0), 2, C.ink); t.set(at(2), 0, C.ink);
    },

    scatter: {
        tuft(t, C) {
            // Five blades fanning out, sunlit on the right.
            const blades = [[11, 5, -2], [13, 9, -1], [16, 12, 0], [18, 8, 1], [21, 6, 3]];
            for (const [bx, h, lean] of blades) {
                for (let i = 0; i < h; i++) {
                    const x = bx + Math.round((i / h) ** 1.6 * lean);
                    const c = i < 2 ? C.gDeep : i < h - 3 ? C.gShade : i < h - 1 ? C.gLit : C.rim;
                    t.set(x, TILE - 1 - i, c);
                    if (i < h - 2 && i > 0) t.set(x + 1, TILE - 1 - i, i < 3 ? C.gShade : C.gLit);
                }
            }
        },
        stone(t, C) {
            // A mossy river stone. Wider than tall so it reads as resting.
            t.stamp(10, TILE - 7, [
                '...hhhh.....',
                '.hhmmmmhh...',
                'hmmmmmmmmm..',
                'mmmmmmmmmss.',
                'mmmmmmmsssss',
                'gsssssssssgg',
                '.ggdddddgg..',
            ], { h: C.rim, m: C.moss, s: C.gDeep, g: C.gShade, d: C.gDark });
        },
        sprout(t, C) {
            // A seedling with one pale bloom. Paper, not coin gold.
            t.stamp(11, TILE - 13, [
                '....bb....',
                '...bbbb...',
                '...bhbb...',
                '....bb....',
                '....s.....',
                '.ll.s.....',
                'lhhls..ll.',
                '.lllsllhhl',
                '...lsslll.',
                '....s.....',
                '....s.....',
                '...dsd....',
                '..ddsdd...',
            ], { b: C.bloom, h: C.gHi, l: C.gLit, s: C.gShade, d: C.gDeep });
            t.set(15, TILE - 11, C.rim);
        },
    },
};

// ═══ 2 · PRISM HOLLOW ═══════════════════════════════════════════════════════
/*
 * Faceted violet basalt, lit by its own geology. The facets are real facets -
 * a wrapping Voronoi field under an octagonal metric, so every cell is a
 * straight-edged polygon - and each is one flat value. The old tile made its
 * "facets" from thresholded block noise, which is why they clumped into a
 * recurring blot.
 *
 * The lit-to-dark handoff is per FACET, not per row: a cell near the surface
 * is lifted three steps, the next rank two, then one. The boundary between
 * lit rock and dark rock is therefore a run of facet edges rather than the
 * ruled line the old tile had.
 *
 * Every standable top carries the cyan lip. In a world this dark it is the
 * only horizontal the eye can find, and "cyan means you can stand here" is a
 * rule a five-year-old learns in one screen.
 */
const prism_hollow = {
    colours(tok) {
        return {
            ink: tok('ink_world'),
            lipHi: tok('enemy_pop'),
            lip: tok('accent'),
            glow: tok('ground_lit', 'accent', 0.34),
            // basalt, light to dark, in half steps between the theme's own violets
            rock: [
                tok('ground_lit', 'paper', 0.11),
                tok('ground_lit'),
                tok('ground_lit', 'mid', 0.5),
                tok('mid'),
                tok('mid', 'primary', 0.5),
                tok('primary'),
                tok('primary', 'ground_shadow', 0.5),
                tok('ground_shadow'),
                tok('ground_shadow', 'sky_bottom', 0.5),
                tok('sky_bottom'),
                tok('sky_top'),
            ],
            seam: tok('accent', 'ground_shadow', 0.5),
            seamDim: tok('accent', 'ground_shadow', 0.78),
            spark: tok('light'),
            sparkDim: tok('light', 'ground_shadow', 0.55),
            white: tok('paper'),
        };
    },

    /**
     * The facet field. For a pixel, which cell it is in, that cell's flat tone
     * (0 light, 1 mid, 2 dark), where the cell's seed really is - which can be
     * a row above or below this tile, since the field wraps - and whether the
     * pixel sits on the cell's lit upper-left edge.
     */
    facets(seed) {
        const seeds = spread(seed + 1, 10, 8);
        const nearest = (x, y) => {
            let best = 1e9, id = 0, sy = 0;
            seeds.forEach(([px, py], i) => {
                for (const oy of [-TILE, 0, TILE]) {
                    const dx = Math.abs(wrapDelta(x, px)), dy = Math.abs(y - (py + oy));
                    // A diamond metric, stretched upright: cell walls come out at
                    // 45 degrees and the cells stand tall, like shards. A round
                    // metric gave cobbles, which is the wrong rock.
                    const d = dx + 0.62 * dy;
                    if (d < best) { best = d; id = i; sy = py + oy; }
                }
            });
            return { id, sy };
        };
        return (x, y) => {
            const here = nearest(x, y);
            const up = nearest(x, y - 1).id !== here.id;
            const left = nearest(x - 1, y).id !== here.id;
            const down = nearest(x, y + 1).id !== here.id;
            const right = nearest(x + 1, y).id !== here.id;
            // Two tones only, half a step apart. The old field had three, and
            // wherever two dark cells met they fused into the one blot the eye
            // then found in every tile.
            return { tone: here.id % 2, sy: here.sy, litEdge: up || left, darkEdge: (down || right) && !(up || left) };
        };
    },

    /** One rock pixel: a facet's tone, its bevel, lifted by how near the light it is. */
    rockAt(C, cell, lift) {
        let level = 6 + cell.tone - lift * 2;
        // The bevel is two half-steps where the rock is lit and one where it
        // is not: detail falls away with the light, so deep fill goes quiet.
        const bevel = lift > 0 ? 2 : 1;
        if (cell.litEdge) level -= bevel;
        else if (cell.darkEdge) level += bevel;
        return C.rock[Math.max(0, Math.min(10, level))];
    },

    /**
     * Crystal dust: six alike glints, evenly spread, and nothing else.
     *
     * The bible asks for crystal seams through the fill, and three ways of
     * drawing one have now been tried and looked at in the game. A branching
     * seam printed as a row of stick figures. Diamond embeds printed as polka
     * dots. A 45-degree vein that wraps onto itself is truly continuous - and
     * at 32px spacing reads as rain. With ONE fill tile, any mark with a shape
     * becomes a grid of that shape. A real seam needs a second fill tile or a
     * decoration tile; until the compiler places one, the vein lives on the
     * platform, which is a short run and can carry it.
     */
    dust(t, C, seed, yMin = 0) {
        spread(seed + 5, 6, 9).forEach(([x, y], i) => {
            if (y < yMin) return;
            t.set(x, y, i % 3 === 0 ? C.seam : C.seamDim);
            if (i % 3 === 0) t.set(x + 1, y + 1, C.seamDim);
        });
    },

    lip(t, C) {
        t.row(0, C.ink);
        t.row(1, C.lipHi);
        t.row(2, C.lip);
        // The glow spills one row into the rock, broken, never a soft band.
        for (let x = 0; x < TILE; x++) if (hash(x >> 1, 3, 37) > 0.55) t.set(x, 3, C.glow);
    },

    surface(t, C, seed) {
        const field = this.facets(seed);
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            const cell = field(x, y);
            // Lit by facet, not by row - but the first rows under the lip are
            // lit regardless, so the top is one unbroken band before it breaks
            // up into shards.
            let lift = cell.sy < 9 ? 3 : cell.sy < 16 ? 2 : cell.sy < 23 ? 1 : 0;
            if (y <= 6) lift = 3;
            else if (y <= 8) lift = Math.max(lift, 2);
            t.set(x, y, this.rockAt(C, cell, lift));
        }
        this.dust(t, C, seed, 15);
        this.lip(t, C);
    },

    fill(t, C, seed) {
        const field = this.facets(seed);
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            t.set(x, y, this.rockAt(C, field(x, y), 0));
        }
        this.dust(t, C, seed);
    },

    /**
     * A slab with a crystal vein through it. The vein is the platform's
     * signature and is safe here, because a platform is a short run: on the
     * ground the same mark would repeat thirty times and become wallpaper.
     */
    platform(t, C, seed) {
        const field = this.facets(seed + 100);
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            const cell = field(x, y);
            let lift = cell.sy < 13 ? 3 : cell.sy < 22 ? 2 : 1;
            if (y <= 7) lift = 3;
            if (y >= 26) lift = 0;
            t.set(x, y, this.rockAt(C, cell, lift));
        }
        // The vein: three unequal runs, bright at each elbow. Not a zig-zag -
        // a regular saw edge is the one silhouette this game keeps for hazards.
        const elbows = [[0, 18], [9, 15], [14, 20], [25, 16], [32, 18]];
        for (let i = 0; i < elbows.length - 1; i++) {
            const [x0, y0] = elbows[i], [x1, y1] = elbows[i + 1];
            for (let x = x0; x < x1; x++) {
                const y = Math.round(y0 + (y1 - y0) * ((x - x0) / (x1 - x0)));
                t.set(x, y, x === x0 ? C.lipHi : C.lip);
                t.set(x, y + 1, C.seamDim);
            }
        }
        // A broken underside in flat steps, so the bottom is a finished edge
        // and not a cut. Steps, not teeth: a saw edge is a hazard's shape.
        let x0 = 0;
        partition(seed + 7, 3, 7).forEach((w, i) => {
            const h = [1, 3, 2, 1, 2, 3][i % 6];
            for (let x = x0; x < x0 + w; x++) for (let y = TILE - 1 - h; y <= TILE - 2; y++) t.set(x, y, C.rock[10]);
            x0 += w;
        });
        this.lip(t, C);
        t.row(TILE - 1, C.ink);
    },

    cap(t, C, side, kind) {
        const at = fromEdge(side);
        // A crystal breaks along a plane: the end is one clean bevel, a lit
        // facet at the corner and a shadowed one down the side.
        for (let i = 1; i < 8; i++) for (let y = 3; y < 12 - i; y++) t.set(at(i), y, i + y < 8 ? C.rock[0] : C.rock[1]);
        const faceEnd = kind === 'platform' ? TILE - 2 : 23;
        for (let y = 11; y <= faceEnd; y++) {
            for (const i of [1, 2]) {
                const at0 = C.rock.indexOf(t.get(at(i), y));
                if (at0 >= 0) t.set(at(i), y, C.rock[Math.min(10, at0 + (i === 1 ? 3 : 1))]);
            }
        }
        inkEdge(t, at, C, kind !== 'platform');
        const cut = 3;
        for (let i = 0; i < cut; i++) for (let y = 0; y < cut - i; y++) t.set(at(i), y, null);
        for (let i = 0; i <= cut; i++) t.set(at(i), cut - i, C.ink);
        if (kind === 'platform') {
            for (let i = 0; i < 3; i++) for (let y = 0; y < 3 - i; y++) t.set(at(i), TILE - 1 - y, null);
            for (let i = 0; i <= 3; i++) t.set(at(i), TILE - 1 - (3 - i), C.ink);
        }
    },

    scatter: {
        tuft(t, C) {
            // Glow-moss: a low rounded cushion with a few lit beads. Nothing
            // here stands up in points - cyan points would be a hazard, and in
            // this world cyan is the promise that you can stand on something.
            t.stamp(9, TILE - 5, [
                '....mmm..mm...',
                '..mmlmmmmlmm..',
                '.mmmmmlmmmmmm.',
                'mdmmdmmmdmmdmm',
                'ddrdddrdddrddd',
            ], { l: C.lip, m: C.seam, d: C.seamDim, r: C.rock[3] });
        },
        stone(t, C) {
            // A basalt chip with one lit facet.
            t.stamp(10, TILE - 7, [
                '....aab.....',
                '..aaabbbb...',
                '.aaabbbbbcc.',
                'aaabbbbbcccc',
                'bbbbbbccccdd',
                'ccccccccdddd',
                '.dddddddddd.',
            ], { a: C.rock[0], b: C.rock[1], c: C.rock[3], d: C.rock[7] });
            t.set(13, TILE - 5, C.seam);
        },
        sprout(t, C) {
            // A light-bulb fungus: the one magenta thing at ground level.
            t.stamp(12, TILE - 11, [
                '..pppp..',
                '.pwppps.',
                'pwppppss',
                'pppppsss',
                '.ssssss.',
                '...rr...',
                '...rr...',
                '...rc...',
                '..rrc...',
                '..rcc...',
                '.rrccc..',
            ], { p: C.spark, w: C.white, s: C.sparkDim, r: C.rock[1], c: C.rock[5] });
        },
    },
};

// ═══ 3 · SUGARSTORM ═════════════════════════════════════════════════════════
/*
 * A candy-striped boardwalk on a painted scaffold. Machined, so everything
 * here is allowed to repeat, and does - the grid is the architecture.
 *
 * Three things the old tile got wrong, in order of how much they cost:
 *   - It shaded pink toward black, which is a plum the theme never declares.
 *     Every dark here is one of the theme's own purples.
 *   - Its plank band was 12px of near-uniform pink. This one is a cream rail
 *     over a 12px skirt of alternating pink and cream boards, each with its
 *     own highlight and foot shadow.
 *   - Its bracing was 1px of deep-on-deeper. This is a 3px magenta beam with a
 *     lit edge and a cast shadow, on a panel two full steps darker.
 *
 * The platform is a different object from the ground on purpose: a marquee
 * board with a bulb strip over a chrome bumper bar. They share only the cream
 * rail, which is this world's "you can stand here".
 */
const sugarstorm = {
    colours(tok) {
        return {
            ink: tok('ink_world'),
            white: tok('paper'),
            cream: tok('ground_lit'),
            creamSh: tok('enemy_pop'),
            pink: tok('ground_shadow'),
            pinkHi: tok('ground_shadow', 'ground_lit', 0.3),
            pinkSh: tok('primary'),
            seam: tok('mid'),
            beamHi: tok('mid', 'enemy_pop', 0.22),
            beam: tok('mid'),
            beamSh: tok('far'),
            purple: tok('secondary'),
            panel: tok('boardBg'),
            panelSh: tok('boardBg', 'deep', 0.55),
            deep: tok('deep'),
            teal: tok('light'),
            tealSh: tok('light', 'ink_world', 0.42),
            bulb: tok('accent'),
            bulbOff: tok('accent', 'boardBg', 0.6),
        };
    },

    /** The painted scaffold: panel, X-brace, post and rail, with cast shadows. */
    scaffoldAt(C, x, y, shaded) {
        x = mod(x); y = mod(y);
        const post = x <= 2;
        const rail = y <= 2;
        const fwd = mod(x - y);               // the "\" brace
        const back = mod(x + y);              // the "/" brace
        let c;
        // The frame is three pixels and fully lit; the braces are two and a
        // step down. Everything at one weight was a net, and a net is loud.
        if (post) c = x === 0 ? C.beamHi : x === 1 ? C.beam : C.beamSh;
        else if (rail) c = y === 0 ? C.beamHi : y === 1 ? C.beam : C.beamSh;
        else if (back === 0) c = C.beam;
        else if (back === 1) c = C.beamSh;
        else if (fwd === 0) c = C.beam;
        else if (fwd === TILE - 1) c = C.beamSh;
        else {
            // The panel, with a one-pixel cast shadow under the frame only.
            c = (x === 3 || y === 3) ? C.deep : C.panel;
        }
        if (shaded) c = c === C.beamHi ? C.beam : c === C.beam ? C.beamSh : c === C.beamSh ? C.panel : c === C.panel ? C.panelSh : c;
        return c;
    },

    /** Teal bolt where the braces cross, and a yellow one on each post joint. */
    bolts(t, C, yMin = 0) {
        if (16 >= yMin) {
            t.set(15, 15, C.white); t.set(16, 15, C.teal);
            t.set(15, 16, C.teal); t.set(16, 16, C.tealSh);
        }
        if (1 >= yMin) { t.set(1, 1, C.bulb); }
    },

    /** Cream rail, then `rows` of candy-striped boards ending on `rows` + 4. */
    deck(t, C, rows) {
        t.row(0, C.ink);
        t.row(1, C.white);
        t.row(2, C.cream);
        t.row(3, C.cream);
        t.row(4, C.creamSh);
        const y0 = 5, y1 = y0 + rows - 1;
        for (let x = 0; x < TILE; x++) {
            const k = mod(x, 8);
            const isPink = Math.floor(x / 8) % 2 === 0;
            for (let y = y0; y <= y1; y++) {
                let c;
                if (isPink) {
                    c = k === 0 ? C.seam : k === 1 ? C.pinkHi : C.pink;
                    if (y >= y1 - 1 && k !== 0) c = C.pinkSh;
                } else {
                    c = k === 0 ? C.pink : k === 1 ? C.white : C.cream;
                    if (y >= y1 - 1 && k !== 0) c = C.creamSh;
                }
                t.set(x, y, c);
            }
            // One nail per board.
            if (k === 4 && rows > 6) t.set(x, y0 + 2, isPink ? C.seam : C.pink);
        }
        return y1;
    },

    surface(t, C) {
        const y1 = this.deck(t, C, 12);
        t.row(y1 + 1, C.deep);
        // The joist the boards sit on.
        t.row(y1 + 2, C.beamHi);
        t.row(y1 + 3, C.purple);
        t.row(y1 + 4, C.purple);
        t.row(y1 + 5, C.deep);
        for (let y = y1 + 6; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            // Under the deck the scaffold is in the deck's shadow for a few rows.
            t.set(x, y, this.scaffoldAt(C, x, y, y < y1 + 9));
        }
    },

    fill(t, C) {
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) t.set(x, y, this.scaffoldAt(C, x, y, false));
        this.bolts(t, C);
    },

    platform(t, C) {
        const y1 = this.deck(t, C, 5);
        t.row(y1 + 1, C.deep);
        // Marquee board.
        const top = y1 + 2, bottom = 25;
        for (let y = top; y <= bottom; y++) for (let x = 0; x < TILE; x++) {
            t.set(x, y, y === top ? C.purple : y === bottom ? C.beamSh : C.panel);
        }
        // Bulb strip: every other bulb lit, which is the chase caught mid-step.
        // A lit bulb is 3px with a white heart so it survives 1x; a dark one
        // is 2px and a step off the board.
        const by = 16;
        for (let b = 0; b < 4; b++) {
            const x = b * 8 + 3;
            if (b % 2 === 0) {
                t.rect(x, by, 3, 3, C.bulb);
                t.set(x, by, C.white); t.set(x + 1, by, C.white); t.set(x, by + 1, C.white);
                t.set(x + 2, by + 2, C.bulbOff);
                for (let k = 0; k < 3; k++) { t.set(x + k, by + 3, C.panelSh); t.set(x + 3, by + k, C.panelSh); }
            } else {
                t.rect(x, by + 1, 2, 2, C.bulbOff);
                t.set(x + 1, by + 2, C.panelSh);
            }
        }
        t.row(26, C.deep);
        // Chrome bumper bar. This is the one world lit from below, so the
        // brightest line of the bar is its underside.
        t.row(27, C.tealSh);
        t.row(28, C.teal);
        t.row(29, C.white);
        t.row(30, C.teal);
        t.row(TILE - 1, C.ink);
    },

    cap(t, C, side, kind) {
        const at = fromEdge(side);
        if (kind === 'platform') {
            // The bumper: a chrome tube wrapping the whole end.
            const tube = [C.ink, C.tealSh, C.teal, C.white, C.teal, C.tealSh, C.deep];
            tube.forEach((c, i) => t.col(at(i), c));
            for (let i = 1; i < tube.length - 1; i++) {
                t.set(at(i), 0, C.ink); t.set(at(i), TILE - 1, C.ink);
            }
            // Rounded ends.
            for (const y of [0, TILE - 1]) { t.set(at(0), y, null); t.set(at(1), y, null); }
            for (const y of [1, TILE - 2]) { t.set(at(0), y, null); t.set(at(1), y, C.ink); }
            t.set(at(2), 0, C.ink); t.set(at(2), TILE - 1, C.ink);
            t.set(at(0), 2, C.ink); t.set(at(0), TILE - 3, C.ink);
            return;
        }
        // The ground ends on a barber-pole post.
        for (let y = 0; y < TILE; y++) {
            t.set(at(0), y, C.ink);
            for (let i = 1; i <= 5; i++) {
                const stripe = mod(i + y, 8) < 4;
                let c = stripe ? C.pinkSh : C.cream;
                if (i === 1) c = stripe ? C.pink : C.white;
                if (i === 5) c = stripe ? C.seam : C.creamSh;
                t.set(at(i), y, c);
            }
            t.set(at(6), y, y < 5 ? t.get(at(6), y) : C.deep);
        }
        // The post's cap is the rail, so the top line runs to the very end.
        for (let i = 1; i <= 5; i++) { t.set(at(i), 0, C.ink); t.set(at(i), 1, C.white); t.set(at(i), 2, C.cream); t.set(at(i), 3, C.creamSh); t.set(at(i), 4, C.seam); }
        t.set(at(0), 0, null); t.set(at(1), 0, C.ink); t.set(at(0), 1, C.ink);
    },

    scatter: {
        tuft(t, C) {
            // Confetti that has landed, and one streamer still curling.
            const bits = [[8, 31, 'bulb'], [9, 31, 'bulb'], [13, 31, 'pinkSh'], [14, 31, 'pinkSh'],
                [18, 31, 'white'], [19, 31, 'white'], [24, 31, 'bulb'], [25, 30, 'bulb'], [12, 26, 'pinkSh'],
                [20, 25, 'teal'], [16, 23, 'bulb'], [24, 27, 'cream'], [9, 27, 'teal']];
            for (const [x, y, name] of bits) t.set(x, y, C[name]);
            // A ribbon lying in a loose wave. It was a tighter curl once, and
            // the curl was a perfect "2" - in a maths game. Check any squiggle
            // drawn here against the digits before keeping it.
            t.stamp(11, TILE - 4, ['..tt....tt..', '.t..t..t..t.', 't....tt....t'], { t: C.teal });
        },
        stone(t, C) {
            // A dropped popcorn box, striped like everything else here.
            t.stamp(11, TILE - 12, [
                '..w.ww.w..',
                '.wwwwwwww.',
                '.wcwwcwwc.',
                'wwwwwwwwww',
                'pcwpcwpcwp',
                'pcwpcwpcwp',
                'pcwpcwpcwp',
                '.pcwpcwpc.',
                '.pcwpcwpc.',
                '.pcwpcwpc.',
                '..pcwpcw..',
                '..sssssss.',
            ], { w: C.white, c: C.cream, p: C.pinkSh, s: C.seam });
        },
        sprout(t, C) {
            // A pennant on a stick.
            t.stamp(13, TILE - 15, [
                'c.......',
                'ctttt...',
                'cwttttt.',
                'ctttttts',
                'cttttss.',
                'ctsss...',
                'c.......',
                'c.......',
                'c.......',
                'k.......',
                'k.......',
                'k.......',
                'k.......',
                'k.......',
                'k.......',
            ], { c: C.cream, k: C.creamSh, t: C.teal, w: C.white, s: C.tealSh });
        },
    },
};

// ═══ 4 · GEYSERWORKS ════════════════════════════════════════════════════════
/*
 * Riveted iron plate laid over columnar basalt - the Icelandic kind, standing
 * in hexagonal pillars. Both are regular by nature, so both may repeat.
 *
 * What makes a band read as metal rather than concrete is the highlight, not
 * the colour: a hard specular line on the top edge, a dark bevel straight
 * under it, rivets that each carry their own light and shadow pixel. The old
 * top band had none of those and one flat value.
 *
 * The old fill was two steps below `ground_shadow` - near black. Basalt here
 * is `ground_shadow` and up, with a lit left face on every column, so deep
 * ground is rock you can see and not a hole in the screen.
 *
 * The platform is a rust-painted truss girder: the one orange object the
 * player stands on, against grey ground. Its bottom flange is rim-lit from
 * below, because in this world the light is under you.
 */
const geyserworks = {
    colours(tok) {
        return {
            ink: tok('ink_world'),
            spec: tok('enemy_pop'),
            specLo: tok('enemy_pop', 'buttonBg', 0.16),
            bevel: tok('buttonBg', 'enemy_pop', 0.45),
            iron: [
                tok('buttonBg', 'enemy_pop', 0.17),
                tok('buttonBg'),
                tok('ground_lit'),
                tok('ground_lit', 'ink_world', 0.4),
            ],
            // basalt, light to dark
            rock: [
                tok('secondary', 'enemy_pop', 0.12),
                tok('secondary'),
                tok('secondary', 'ground_shadow', 0.35),
                tok('secondary', 'ground_shadow', 0.7),
                tok('ground_shadow'),
                tok('ground_shadow', 'ink_world', 0.4),
                tok('ground_shadow', 'ink_world', 0.75),
            ],
            warm: tok('ground_lit'),
            rust: [
                tok('primary'),
                tok('primary', 'sky_bottom', 0.25),
                tok('sky_bottom', 'primary', 0.25),
                tok('sky_bottom'),
            ],
            hole: tok('sky_top'),
        };
    },

    /** Where each pillar starts. Two of unequal width: at 1x a pillar has to be
     *  a shape, and three to a tile read as ribbing. */
    COLUMNS: [0, 18],

    basaltAt(C, x, y, seed, shade = 0) {
        x = mod(x); y = mod(y);
        let ci = 0;
        for (let i = 0; i < this.COLUMNS.length; i++) if (x >= this.COLUMNS[i]) ci = i;
        const x0 = this.COLUMNS[ci];
        const w = (ci + 1 < this.COLUMNS.length ? this.COLUMNS[ci + 1] : TILE) - x0;
        const k = x - x0;
        // A hexagonal pillar seen side-on shows two faces meeting at an arris:
        // a broad lit one and a narrower one in shadow.
        const arris = Math.round(w * 0.6);
        const lit = k < arris;
        // Each pillar is jointed at its own two heights, and the joint steps
        // a pixel where it crosses the arris - the way a real column breaks.
        const j1 = 3 + Math.floor(hash(ci, 1, seed) * 10);
        const j2 = j1 + 12 + Math.floor(hash(ci, 2, seed) * 7);
        const yy = mod(y - (lit ? 0 : 1));
        const onJoint = yy === mod(j1) || yy === mod(j2);
        // The top of each drum catches the light for two rows under its joint.
        const cap = [1, 2].some(d => yy === mod(j1 + d) || yy === mod(j2 + d));
        // The two drums of a pillar are cut from slightly different rock.
        const drum = mod(yy - j1) < mod(j2 - j1) ? 0 : 1;
        const pale = (ci + drum) % 2 === 0;

        let level;
        if (k === 0) level = 6;                         // the crack between pillars
        else if (onJoint) level = 5;
        else if (lit) level = k === 1 ? 1 : cap ? 1 : pale ? 2 : 3;
        else level = cap ? 3 : 4;
        return C.rock[Math.min(6, level + shade * 2)];
    },

    rivet(t, C, x, y) {
        t.set(x, y, C.spec); t.set(x + 1, y, C.iron[0]);
        t.set(x, y + 1, C.iron[2]); t.set(x + 1, y + 1, C.iron[3]);
        t.set(x + 2, y + 1, C.iron[3]); t.set(x + 1, y + 2, C.iron[3]);
    },

    /**
     * The walking edge both the ground and the girder share: five rows of bare
     * worn metal, the brightest thing in the tile, over a hard dark bevel. The
     * dashes are tread plate. Returns the first free row.
     */
    tread(t, C) {
        t.row(0, C.ink);
        t.row(1, C.spec);
        for (let x = 0; x < TILE; x++) {
            t.set(x, 2, mod(x, 4) < 2 ? C.spec : C.specLo);
            t.set(x, 3, C.specLo);
            t.set(x, 4, mod(x + 2, 4) < 2 ? C.specLo : C.iron[0]);
            t.set(x, 5, C.iron[0]);
        }
        t.row(6, C.ink);
        return 7;
    },

    surface(t, C, seed) {
        // The plate face: one plate per tile. Metal is read from its bands - a
        // lit bevel, a broad face, a darker foot, and the furnace caught along
        // the bottom edge - so each of those is a clean row and nothing is noise.
        const y0 = this.tread(t, C), y1 = 19;
        for (let y = y0; y <= y1; y++) for (let x = 0; x < TILE; x++) {
            let c = C.iron[0];
            if (y === y0) c = C.bevel;
            else if (y >= y1 - 3 && y < y1) c = C.iron[1];
            else if (y === y1) c = C.rust[2];
            if (x === 0) c = y === y1 ? C.ink : C.iron[3];
            else if (x === 1 && y > y0 && y < y1) c = C.bevel;
            else if (x === TILE - 1 && y > y0 && y < y1) c = C.iron[2];
            t.set(x, y, c);
        }
        for (const px of [4, 15, 26]) this.rivet(t, C, px, 10);
        t.row(y1 + 1, C.ink);
        for (let y = y1 + 2; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            // The plate overhangs, so the first rows of basalt are in its shadow.
            t.set(x, y, this.basaltAt(C, x, y, seed, y < y1 + 4 ? 2 : y < y1 + 7 ? 1 : 0));
        }
        // Rust weeping from one rivet, down the plate and onto the rock.
        for (let i = 0; i < 13; i++) {
            const y = 13 + i;
            if (y === y1 + 1) continue;
            t.set(16, y, i < 3 ? C.rust[1] : i < 9 ? C.rust[2] : C.rust[3]);
            if (i > 0 && i < 5) t.set(15, y, C.rust[2]);
        }
        for (let i = 0; i < 5; i++) t.set(5, 13 + i, i < 2 ? C.rust[1] : C.rust[2]);
    },

    fill(t, C, seed) {
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) t.set(x, y, this.basaltAt(C, x, y, seed));
    },

    /**
     * A rust-painted plate girder with round lightening holes. The holes are
     * the open drop the bible asks a grating to show.
     *
     * They are ROUND on purpose. The first draft was a V-truss, and it looked
     * good - as a row of orange triangles on a dark ground, which is this
     * game's drawing of a hazard (BRAND_SYSTEM 5.2: jagged means it hurts,
     * round means it is safe). A platform must never borrow that shape.
     */
    platform(t, C) {
        const top = this.tread(t, C);
        this.web(t, C, top, 0, TILE - 1, [8, 24]);
        // A stiffener between each pair of holes, riveted top and bottom.
        for (const sx of [0, 16]) this.stiffener(t, C, top, sx);
        // Bottom flange, lit from the furnace below.
        t.row(26, C.ink);
        t.row(27, C.iron[1]);
        t.row(28, C.iron[2]);
        t.row(29, C.rust[1]);
        t.row(30, C.rust[0]);
        t.row(TILE - 1, C.ink);
    },

    /** Rows the girder's web ends on. */
    WEB_BOTTOM: 25,

    /** The web between two columns, with a hole centred on each of `holes`. */
    web(t, C, top, x0, x1, holes) {
        const bottom = this.WEB_BOTTOM;
        for (let y = top; y <= bottom; y++) for (let x = x0; x <= x1; x++) {
            t.set(x, y, y === top ? C.rust[0] : y <= top + 2 ? C.rust[1] : y >= bottom - 1 ? C.rust[3] : C.rust[2]);
        }
        // Each hole is cut through plate with a thickness: the upper inside
        // edge is in shadow, the lower one catches the light.
        const cy = (top + bottom + 1) / 2;
        for (const cx of holes) {
            for (let y = top + 1; y < bottom; y++) for (let x = cx - 7; x < cx + 7; x++) {
                const d = Math.hypot(x + 0.5 - cx, y + 0.5 - cy);
                if (d <= 4.6) t.set(x, y, C.hole);
                else if (d <= 5.7) t.set(x, y, y + 0.5 < cy ? C.rust[3] : C.rust[0]);
            }
        }
    },

    stiffener(t, C, top, sx) {
        for (let y = top + 1; y <= this.WEB_BOTTOM; y++) { t.set(sx, y, C.rust[1]); t.set(sx + 1, y, C.rust[3]); }
        for (const ry of [top + 2, this.WEB_BOTTOM - 3]) {
            t.set(sx - 2, ry, C.spec); t.set(sx - 1, ry, C.rust[0]);
            t.set(sx - 2, ry + 1, C.rust[3]); t.set(sx - 1, ry + 1, C.rust[3]);
        }
    },

    cap(t, C, side, kind) {
        const at = fromEdge(side);
        if (kind === 'platform') {
            // The hole nearest the end would be cut in half by the end plate,
            // so the last panel of web is solid.
            t.wrapX = false;
            this.web(t, C, 7, Math.min(at(0), at(15)), Math.max(at(0), at(15)), []);
            // An end plate, bolted on. Nothing in this world just stops. The
            // tread runs over the top of it, so the walking line is unbroken.
            for (let y = 7; y < TILE - 1; y++) {
                t.set(at(1), y, C.bevel);
                for (let i = 2; i <= 5; i++) t.set(at(i), y, y === 7 ? C.bevel : C.iron[0]);
                t.set(at(6), y, C.iron[2]);
                t.set(at(7), y, C.ink);
            }
            for (const by of [10, 21]) {
                t.set(at(3), by, C.spec); t.set(at(4), by, C.bevel);
                t.set(at(3), by + 1, C.iron[2]); t.set(at(4), by + 1, C.iron[3]);
            }
            for (let i = 1; i <= 6; i++) { t.set(at(i), 30, C.rust[0]); t.set(at(i), 29, C.rust[1]); }
            inkEdge(t, at, C, false);
            t.set(at(0), 0, null); t.set(at(1), 0, C.ink); t.set(at(0), 1, C.ink);
            t.set(at(0), TILE - 1, null); t.set(at(0), TILE - 2, C.ink);
            return;
        }
        // Ground: the plate folds over the end, with one more rivet to hold it.
        for (let y = 1; y <= 19; y++) {
            t.set(at(1), y, y <= 3 ? C.spec : y === 6 ? C.ink : y === 19 ? C.rust[2] : C.bevel);
            if (y > 6 && y < 19) { t.set(at(2), y, C.iron[0]); t.set(at(3), y, C.iron[1]); t.set(at(4), y, C.iron[2]); }
        }
        inkEdge(t, at, C, true);
        t.set(at(0), 0, null); t.set(at(1), 0, C.ink); t.set(at(0), 1, C.ink);
    },

    scatter: {
        tuft(t, C) {
            // Stray rebar: three bent rusty wires, the weeds of a foundry.
            const wires = [[12, 7, -2], [16, 11, 1], [20, 6, 3]];
            for (const [bx, h, lean] of wires) {
                for (let i = 0; i < h; i++) {
                    const x = bx + Math.round((i / h) ** 2 * lean);
                    t.set(x, TILE - 1 - i, i === h - 1 ? C.spec : i > h / 2 ? C.rust[1] : C.rust[2]);
                }
            }
        },
        stone(t, C) {
            // A lump of slag, still warm at one crack.
            t.stamp(10, TILE - 7, [
                '...aaab.....',
                '.aabbbbbb...',
                'abbbbbbcccc.',
                'bbbbrbbccccc',
                'bbbrcccccddd',
                'ccccccccdddd',
                '.dddddddddd.',
            ], { a: C.rock[0], b: C.rock[1], c: C.rock[4], d: C.rock[6], r: C.rust[1] });
        },
        sprout(t, C) {
            // A capped standpipe on a bolted flange.
            t.stamp(12, TILE - 12, [
                '.ssssss.',
                'shhiiiid',
                '.dddddd.',
                '..hiid..',
                '..hiid..',
                '..hrid..',
                '..hrid..',
                '..hiid..',
                '..hiid..',
                'shhiiiid',
                'siiiiiid',
                '.dddddd.',
            ], { s: C.spec, h: C.iron[0], i: C.iron[1], d: C.iron[3], r: C.rust[1] });
        },
    },
};

// ═══ 5 · AURORA SPIRE ═══════════════════════════════════════════════════════
/*
 * Emberwood's ground, torn loose and lifted: turf over pale stone. The rhyme
 * with world 1 is the brief, so the top is the same tufted band - but lit by
 * the aurora rather than the sun, so the light is on top of every clump, not
 * on one shoulder, and it is green.
 *
 * The old stone used three neighbouring values and read as fog. This is
 * coursed masonry across the full ramp the theme has: a near-white capstone
 * course, a mid course, then the body two steps darker with navy joints.
 * Coursed blocks are architecture, so they may repeat without printing as
 * wallpaper - and "edges are clean breaks" is exactly what a block gives you.
 */
const aurora_spire = {
    colours(tok) {
        return {
            ink: tok('ink_world'),
            tip: tok('accent'),
            // Turf runs from the aurora's green toward the theme's slate, not
            // toward its blue: mixed with `primary` it came out as icing.
            turf: [
                tok('accent', 'mid', 0.15),
                tok('accent', 'mid', 0.42),
                tok('accent', 'far', 0.64),
                tok('mid'),
            ],
            // stone, light to dark
            stone: [
                tok('ground_lit', 'focus', 0.55),
                tok('ground_lit'),
                tok('ground_lit', 'ground_shadow', 0.5),
                tok('ground_shadow'),
                tok('ground_shadow', 'mid', 0.28),
                tok('mid', 'ground_shadow', 0.28),
                tok('mid'),
                tok('mid', 'far', 0.5),
                tok('far'),
            ],
            violet: tok('light'),
            white: tok('focus'),
        };
    },

    /**
     * The masonry body. Four courses of unequal height, each with its own
     * block widths and offset. Returns a stone index for a pixel.
     */
    COURSES: [
        { y: 0, h: 11, blocks: [19, 13], off: 5 },
        { y: 11, h: 10, blocks: [14, 18], off: 20 },
        { y: 21, h: 11, blocks: [17, 15], off: 11 },
    ],

    masonryAt(x, y, seed, lift = 0) {
        x = mod(x); y = mod(y);
        const course = this.COURSES.find(c => y >= c.y && y < c.y + c.h);
        const ci = this.COURSES.indexOf(course);
        const row = y - course.y;
        let k = mod(x - course.off), bi = 0;
        while (k >= course.blocks[bi]) { k -= course.blocks[bi]; bi++; }
        const w = course.blocks[bi];
        const face = 5 + ((ci + bi) % 2);                       // two neighbouring faces
        let level;
        // Bed joints are the dark line; head joints are a step softer. The
        // horizontals are what should carry, so the wall reads as strata.
        if (row === 0) level = 8;
        else if (k === 0) level = 7;
        else if (row === 1 || k === 1) level = face - 1;        // lit top and left arris
        else if (row === course.h - 1 || k === w - 1) level = face + 1;
        else level = face;
        // Weathering: a corner knocked off each block, into the joint colour.
        if (row === 1 && k === 1) level = 7;
        if (row === course.h - 1 && k >= w - 2 && (ci + bi) % 2) level = 8;
        if (level >= 7) return level;
        return Math.max(0, Math.min(7, level - lift));
    },

    turf(t, C, seed, depth, flat = false) {
        const clumps = partition(seed + 10, 3, 6);
        const top = flat ? new Array(TILE).fill(0) : tuftedTop(seed + 11, clumps);
        const teeth = partition(seed + 12, 3, 5);
        const bottom = new Array(TILE).fill(depth);
        let x0 = 0;
        teeth.forEach((w, i) => {
            const d = Math.floor(hash(i, 3, seed) * 4);
            for (let k = 0; k < w; k++) {
                const centre = (w - 1) / 2;
                bottom[mod(x0 + k)] = depth + Math.round(d * (1 - Math.abs(k - centre) / (centre + 0.5)));
            }
            x0 += w;
        });
        for (let x = 0; x < TILE; x++) {
            const y0 = top[x];
            if (y0 === 1) t.set(x, 0, null);
            t.set(x, y0, C.ink);
            for (let y = y0 + 1; y <= bottom[x]; y++) {
                const r = y - y0;
                let c;
                if (r === 1) c = C.tip;
                else if (r === 2) c = hash(x >> 1, 2, seed + 15) > 0.55 ? C.tip : C.turf[0];
                else if (r === 3) c = hash(x >> 1, 3, seed + 16) > 0.6 ? C.turf[0] : C.turf[1];
                else if (r === 4) c = C.turf[1];
                else if (y < bottom[x]) c = C.turf[2];
                else c = C.turf[3];
                t.set(x, y, c);
            }
        }
        return bottom;
    },

    /** The pale course that sits under the turf on ground and platform alike. */
    capstones(t, C, seed, bottom, y1) {
        const widths = [17, 15];
        for (let x = 0; x < TILE; x++) {
            let k = mod(x - 6), bi = 0;
            while (k >= widths[bi]) { k -= widths[bi]; bi++; }
            for (let y = bottom[x] + 1; y <= y1; y++) {
                const under = y - bottom[x];
                let level = 1;
                if (k === 0) level = 3;
                else if (k === 1) level = 0;
                else if (y >= y1 - 1) level = 2;
                // Turf shadow on the stone.
                if (under === 1) level = 3;
                if (y === y1) level = k === 0 ? 6 : 3;
                t.set(x, y, C.stone[level]);
            }
        }
    },

    surface(t, C, seed) {
        const bottom = this.turf(t, C, seed, 5);
        this.capstones(t, C, seed, bottom, 16);
        for (let y = 17; y < TILE; y++) for (let x = 0; x < TILE; x++) {
            // The course under the capstones is lifted a step; below it the
            // wall is the fill, in phase.
            t.set(x, y, C.stone[this.masonryAt(x, y, seed, y < 21 ? 1 : 0)]);
        }
        t.row(17, C.stone[8]);
    },

    fill(t, C, seed) {
        for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) t.set(x, y, C.stone[this.masonryAt(x, y, seed)]);
    },

    /**
     * An island, not a ledge: turf, one pale slab, and a finished underside in
     * shadow with roots trailing down it. The only world where the bottom of a
     * platform is something you look at.
     */
    platform(t, C, seed) {
        const bottom = this.turf(t, C, seed + 100, 5, true);
        this.capstones(t, C, seed + 100, bottom, 15);
        t.row(16, C.stone[8]);
        // Broken rock under the slab, darker with depth. The steps between the
        // bands are angled teeth, not ruled lines.
        const tooth = (x, p) => [0, 0, 1, 2, 1, 0, 0, 1][mod(x + p, 8)];
        for (let x = 0; x < TILE; x++) for (let y = 17; y < TILE - 1; y++) {
            const level = y < 19 + tooth(x, 0) ? 5 : y < 22 + tooth(x, 5) ? 6 : y < 26 + tooth(x, 3) ? 7 : 8;
            t.set(x, y, C.stone[level]);
        }
        // Roots: four pale threads against the shadow, each its own length,
        // each with a single kink. Drawn, not scattered - random root pixels
        // read as lettering.
        for (const [x, len, kink, dir] of [[4, 11, 6, 1], [11, 6, 3, -1], [19, 13, 8, -1], [27, 8, 5, 1]]) {
            for (let k = 0; k < len; k++) {
                const rx = x + (k >= kink ? dir : 0);
                t.set(rx, 17 + k, k < 2 ? C.stone[2] : k < len - 3 ? C.stone[3] : C.stone[4]);
                if (k < 2) t.set(rx + 1, 17 + k, C.stone[4]);
            }
        }
        t.row(TILE - 1, C.ink);
    },

    cap(t, C, side, kind) {
        const at = fromEdge(side);
        // Turf laps a little way down the broken end.
        [4, 3, 1].forEach((d, i) => {
            const x = at(i);
            let last = 0;
            for (let y = 0; y < 12; y++) {
                const c = t.get(x, y);
                if (c === C.tip || C.turf.includes(c)) last = y;
            }
            for (let y = last; y <= last + d; y++) t.set(x, y, y === last + d ? C.turf[3] : C.turf[2]);
        });
        // A clean break: one bright arris down the end, then ink.
        const faceEnd = kind === 'platform' ? 15 : 21;
        for (let y = 0; y <= faceEnd; y++) {
            const i = C.stone.indexOf(t.get(at(1), y));
            if (i >= 0) t.set(at(1), y, C.stone[Math.max(0, i - 1)]);
        }
        inkEdge(t, at, C, kind !== 'platform');
        t.set(at(0), 0, null); t.set(at(1), 0, null); t.set(at(0), 1, null);
        t.set(at(1), 1, C.ink); t.set(at(0), 2, C.ink); t.set(at(2), 0, C.ink);
        if (kind === 'platform') {
            // The underside tapers in at the end, like the island it is.
            for (let i = 0; i < 4; i++) for (let y = 0; y < 4 - i; y++) t.set(at(i), TILE - 1 - y, null);
            for (let i = 0; i <= 4; i++) t.set(at(i), TILE - 1 - (4 - i), C.ink);
        }
    },

    scatter: {
        tuft(t, C) {
            // Frost grass, tipped in aurora light.
            const blades = [[11, 5, -2], [14, 10, -2], [16, 7, 0], [19, 11, 2], [22, 5, 3]];
            for (const [bx, h, lean] of blades) {
                for (let i = 0; i < h; i++) {
                    const x = bx + Math.round((i / h) ** 1.6 * lean);
                    const c = i < 2 ? C.turf[3] : i < h - 4 ? C.turf[2] : i < h - 2 ? C.turf[1] : i < h - 1 ? C.turf[0] : C.tip;
                    t.set(x, TILE - 1 - i, c);
                    // Only the foot of a blade is two pixels wide; any more
                    // and a tuft of grass becomes a row of posts.
                    if (i < 2) t.set(x + 1, TILE - 1 - i, C.turf[3]);
                }
            }
        },
        stone(t, C) {
            // A fallen block. Broken square, the way this stone breaks.
            t.stamp(10, TILE - 8, [
                '..aaaaaaa...',
                '.abbbbbbbc..',
                'abbbbbbbbcc.',
                'abbbbbbbbccd',
                'bbbbbbbbcccd',
                'bccccccccddd',
                'cccccccccddd',
                '.dddddddddd.',
            ], { a: C.stone[0], b: C.stone[1], c: C.stone[3], d: C.stone[6] });
        },
        sprout(t, C) {
            // An alpine flower in the aurora's other colour.
            t.stamp(11, TILE - 13, [
                '....vv....',
                '..vvwwvv..',
                '..vwwwwv..',
                '..vvwwvv..',
                '....vv....',
                '....s.....',
                '.ll.s.....',
                'lttls..ll.',
                '.lllslltll',
                '...lsslll.',
                '....s.....',
                '....s.....',
                '...dsd....',
            ], { v: C.violet, w: C.white, t: C.tip, l: C.turf[0], s: C.turf[2], d: C.turf[3] });
        },
    },
};

// ── worlds ──────────────────────────────────────────────────────────────────

const WORLDS = [
    { id: 'emberwood',    seed: 11, painter: emberwood },
    { id: 'prism_hollow', seed: 23, painter: prism_hollow },
    { id: 'sugarstorm',   seed: 37, painter: sugarstorm },
    { id: 'geyserworks',  seed: 53, painter: geyserworks },
    { id: 'aurora_spire', seed: 71, painter: aurora_spire },
];

/*
 * Index, role, and what draws it. This is the other half of the GID table in
 * tools/level_compiler.ts and the two have to agree: the compiler places a cap
 * at each end of any run of two or more cells, and drops one scatter mark on
 * the row above about one surface cell in seven, never on a capped cell.
 */
const ROLES = [
    { index: 0, role: 'ground_surface',     kind: 'surface',  collides: true },
    { index: 1, role: 'ground_fill',        kind: 'fill',     collides: true },
    { index: 2, role: 'platform',           kind: 'platform', collides: true },
    { index: 3, role: 'ground_cap_left',    kind: 'surface',  collides: true,  cap: 'left' },
    { index: 4, role: 'ground_cap_right',   kind: 'surface',  collides: true,  cap: 'right' },
    { index: 5, role: 'platform_cap_left',  kind: 'platform', collides: true,  cap: 'left' },
    { index: 6, role: 'platform_cap_right', kind: 'platform', collides: true,  cap: 'right' },
    { index: 7, role: 'scatter_tuft',       kind: 'scatter',  collides: false, mark: 'tuft' },
    { index: 8, role: 'scatter_stone',      kind: 'scatter',  collides: false, mark: 'stone' },
    { index: 9, role: 'scatter_sprout',     kind: 'scatter',  collides: false, mark: 'sprout' },
];

function paintRole(world, C, role) {
    const p = world.painter;
    if (role.kind === 'scatter') {
        // No wrapping and no outline: scatter is scenery, and BRAND_SYSTEM 5.3
        // reserves the ink line for things the player can touch.
        const t = new Tile({ wrapX: false });
        p.scatter[role.mark](t, C);
        return t;
    }
    const t = new Tile({ wrapY: role.kind === 'fill' });
    p[role.kind](t, C, world.seed);
    if (role.cap) {
        t.wrapX = false;
        p.cap(t, C, role.cap, role.kind === 'platform' ? 'platform' : 'ground');
    }
    return t;
}

/**
 * The contract, asserted on the pixels rather than trusted. A painter that
 * breaks one of these is a bug the game would show as a seam, a hole in a
 * ledge, or a soft edge - cheaper to stop here.
 */
function assertContract(worldId, tiles) {
    const fail = (msg) => { throw new Error(`${worldId}: ${msg}`); };
    for (const role of ROLES) {
        const t = tiles[role.index];
        const opaque = t.p.filter(c => c !== null).length;
        if (role.kind === 'scatter') {
            if (opaque === 0) fail(`${role.role} is empty`);
            if (opaque > TILE * TILE * 0.2) fail(`${role.role} covers ${opaque}px - scatter must stay sparse`);
            continue;
        }
        if (!role.cap && role.kind !== 'surface' && opaque !== TILE * TILE) {
            fail(`${role.role} has ${TILE * TILE - opaque} transparent px; it must be opaque for all 32px`);
        }
        if (role.cap || role.kind === 'surface') {
            // A cap or a tufted top may give up a few pixels to its silhouette.
            if (TILE * TILE - opaque > 24) fail(`${role.role} gives up ${TILE * TILE - opaque}px to transparency`);
        }
    }
}

async function build() {
    const manifest = {
        $comment: 'Live tileset contract. Grid geometry is fixed by tools/level_compiler.ts: '
            + 'a 4x4 sheet of 32px tiles. Indices 0-2 are the surface, fill and platform; '
            + '3-6 are the left/right end caps of a ground or platform run; 7-9 are '
            + 'transparent scatter marks for the decoration layer. '
            + 'Replace a PNG in place to reskin a world; add an entry here plus a PNG to add one. A sheet with worldSkin false is not a world skin and no level may name it. '
            + 'The loader reads every entry, so neither needs a code change. Generated entries come '
            + 'from tools/gen_tilesets.mjs - edit that, not this file. See brand/ASSET_MANIFEST.md.',
        tileWidth: TILE,
        tileHeight: TILE,
        columns: COLS,
        rows: ROWS,
        tilesets: [],
    };

    for (const w of WORLDS) {
        const palette = JSON.parse(
            await readFile(`godot/data/themes/theme_${w.id}.json`, 'utf8')).palette;
        const C = w.painter.colours(tokens(palette));

        const tiles = {};
        const data = Buffer.alloc(SHEET * SHEET * 4, 0);
        for (const role of ROLES) {
            const t = paintRole(w, C, role);
            tiles[role.index] = t;
            const ox = (role.index % COLS) * TILE;
            const oy = Math.floor(role.index / COLS) * TILE;
            for (let y = 0; y < TILE; y++) for (let x = 0; x < TILE; x++) {
                const c = t.p[y * TILE + x];
                if (c === null) continue;
                const i = ((oy + y) * SHEET + ox + x) * 4;
                data[i] = c[0]; data[i + 1] = c[1]; data[i + 2] = c[2]; data[i + 3] = 255;
            }
        }
        assertContract(w.id, tiles);

        // Truecolour, not an indexed palette: sharp's palette mode quantises,
        // and a quantiser is free to nudge a token by a level or two.
        const png = await sharp(data, { raw: { width: SHEET, height: SHEET, channels: 4 } })
            .png({ compressionLevel: 9, palette: false }).toBuffer();
        if (!existsSync(OUT_DIR)) await mkdir(OUT_DIR, { recursive: true });
        const path = `${OUT_DIR}/${w.id}_tiles.png`;
        if (process.argv.includes('--check')) {
            const current = existsSync(path) ? await readFile(path) : Buffer.alloc(0);
            if (!current.equals(png)) {
                console.error(`\n${path} is stale. Run: node tools/gen_tilesets.mjs`);
                process.exit(1);
            }
        } else {
            await writeFile(path, png);
        }

        manifest.tilesets.push({
            key: `${w.id}_tiles`,
            theme: w.id,
            image: `assets/tilesets/${w.id}_tiles.png`,
            source: 'generated',
            tiles: ROLES.map(({ index, role, collides }) => ({ index, role, collides })),
        });
        console.log(`  ${w.id}_tiles.png  ${png.length} bytes`);
    }

    // Authored tilesets the generator does not produce. They belong in the
    // manifest anyway, or the loader ends up with two ways to load a tileset.
    //
    // forest_tiles gets the roles it ACTUALLY HAS, not the roles the generator
    // paints. It is a hand-assembled Kenney sheet with three tiles in it, and
    // when ROLES grew from 3 to 10 it was being handed the full generated list
    // -- which declared four empty cells as colliding. A sheet that says an
    // invisible tile is solid is an invisible wall waiting for the first level
    // that names it. Slice, do not assume.
    const AUTHORED_FOREST_ROLES = 3;

    manifest.tilesets.push({
        key: 'forest_tiles',
        theme: 'forest',
        image: 'assets/tilesets/forest_tiles.png',
        source: 'authored',
        worldSkin: false,
        note: 'Legacy three-tile ground skin (Kenney, CC0). It predates the end caps and '
            + 'decoration scatter the compiler now places, so it cannot dress a world: '
            + 'worldSkin false, and validate-content asserts no compiled level names it.',
        tiles: ROLES.slice(0, AUTHORED_FOREST_ROLES).map(({ index, role, collides }) => ({ index, role, collides })),
    });
    manifest.tilesets.push({
        key: 'spike_hazards',
        theme: null,
        image: 'assets/tilesets/spike_hazards.png',
        source: 'authored',
        note: 'Variable-width hazard frames, sliced at load time. Not a 32px grid.',
        tiles: [],
    });

    return manifest;
}

const manifest = await build();
const serialized = JSON.stringify(manifest, null, 4) + '\n';

if (process.argv.includes('--check')) {
    const current = existsSync(MANIFEST) ? await readFile(MANIFEST, 'utf8') : '';
    if (current !== serialized) {
        console.error(`\n${MANIFEST} is stale. Run: node tools/gen_tilesets.mjs`);
        process.exit(1);
    }
    console.log('\ntilesets and manifest are current');
} else {
    await writeFile(MANIFEST, serialized);
    console.log(`\nwrote ${MANIFEST}`);
}
