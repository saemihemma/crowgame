/**
 * Pixel-art parallax, three strips per world, drawn from each theme's own palette.
 *
 * Each world gets its own PLACE, taken from its "Environment" section in
 * brand/LEVEL_ART_BIBLE.md, instead of the same three sine ridges recoloured
 * five times:
 *
 *   emberwood     conifer hills in three depth-repeats / a dawn tree line / heavy trunks over ferns
 *   prism_hollow  stalactite ceiling over a cyan lake / faceted crystal clusters / dark stalagmites
 *   sugarstorm    ferris wheel and coaster skyline / big tops, helter-skelter, the sign / stalls and bunting
 *   geyserworks   basalt column cliffs with pipework / boilers, tanks, stacks, a gantry / the foreground pipe
 *   aurora_spire  the last world far below, tiny and smoking / floating basalt islands and ice spires / the cloud sea
 *
 * What is kept from the generator this replaces (brand/ASSET_MANIFEST.md
 * "Priority 1 - parallax" explains why each matters):
 *
 * - One horizon. Every strip is 960x576 and hangs upward from its bottom edge;
 *   the height of the art lives in the texture, not in the placement.
 * - Aerial perspective. Far is washed toward the air (`sky_bottom`) and sits
 *   closest to it in value; near is the darkest and heaviest. The luminance of
 *   every layer is pinned to an absolute number and checked on every run, so no
 *   world can come out as one mush or with a middle layer louder than the play
 *   layer in front of it.
 * - Low amplitude toward the viewer. The near mass stays under the platform
 *   line; only a few thin verticals (a trunk, a pole, a stalagmite) rise past it.
 * - Quarter-scale authoring, nearest-neighbour upscale: every edge lands on a
 *   4px block. No anti-aliasing, no blur; the only soft transitions are stepped
 *   bands with a deliberate one-row checker between them.
 * - Tileable on x by construction: every primitive wraps its x coordinate.
 * - Deterministic: seeded LCG, no Math.random(), byte-identical on re-run.
 *
 * Colour law: every colour is a mix between tokens declared in the world's
 * godot/data/themes/theme_<world>.json. Nothing here names a hex.
 *
 * Outline law (BRAND_SYSTEM section 5.3): no outlines, and no lit rim along a
 * flat top - a bright top edge is exactly what a platform looks like.
 *
 * Geometry the art is composed against (16:9, 960x540, horizon at 86%):
 *   authored row r sits at screen y = 4r - 112, so row 28 is the top of the
 *   screen, row 131 is the level floor and row 144 is the horizon. Taller
 *   viewports (tablets) show more of the top, down to row 0, so nothing may be
 *   cut off by the top edge of the strip.
 *
 * Run:      node tools/gen_parallax.mjs
 * Preview:  node tools/gen_parallax.mjs --preview <dir>   (also writes flat
 *           composites over the sky, for a quick look without booting Godot)
 */
import sharp from 'sharp';
import { readFile, writeFile, mkdir } from 'fs/promises';
import { readdirSync } from 'fs';

const SCALE = 4;                    // authored pixel -> screen pixel
const W = 960 / SCALE;              // 240 authored columns, one screen wide
// 576, not 560: 18 whole 32px tiles (sprite_spec.json `parallax`).
const H = 576 / SCALE;              // 144 authored rows

// ---------------------------------------------------------------- colour ---

const hex = (s) => [parseInt(s.slice(1, 3), 16), parseInt(s.slice(3, 5), 16), parseInt(s.slice(5, 7), 16)];
const mix = (a, b, t) => a.map((v, i) => Math.round(v + (b[i] - v) * t));

/**
 * Rec. 709 luminance on the encoded values, 0..1. Not a perceptual space - it
 * only has to order and separate the layers, and it is linear under `mix`, so
 * the fraction that lands on a target is a closed form rather than a search.
 */
const lum = (c) => (0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]) / 255;

/**
 * Move a colour to an exact luminance by mixing toward one of two palette
 * tokens: `up` when it has to get lighter, `down` when darker. Both ends are
 * declared tokens, so the result is still a ramp between tokens.
 */
function toLum(c, target, up, down) {
    const have = lum(c);
    const end = target > have ? up : down;
    const span = lum(end) - have;
    if (Math.abs(span) < 1e-6) return c;
    return mix(c, end, Math.min(1, Math.max(0, (target - have) / span)));
}

// ------------------------------------------------------------ randomness ---

/** Seeded LCG. Math.random() would make every regeneration a meaningless diff. */
function rng(seed) {
    let s = seed >>> 0;
    const next = () => {
        s = (s * 1664525 + 1013904223) >>> 0;
        return s / 4294967296;
    };
    next.range = (a, b) => a + (b - a) * next();
    next.int = (a, b) => Math.floor(a + (b - a + 1) * next());
    next.pick = (list) => list[Math.floor(next() * list.length)];
    return next;
}

const seedOf = (text) => [...text].reduce((a, ch) => (a * 31 + ch.charCodeAt(0)) >>> 0, 7);

/**
 * A ground line across the strip: summed sines with WHOLE numbers of cycles, so
 * column 0 continues from column W-1 and the strip tiles.
 */
function terrain(rand, base, amp, cycles) {
    const waves = cycles.map((c, i) => ({ c, a: amp / (i + 1), p: rand() * Math.PI * 2 }));
    const out = [];
    for (let x = 0; x < W; x++) {
        let y = base;
        for (const w of waves) y -= Math.sin((x / W) * Math.PI * 2 * w.c + w.p) * w.a;
        out.push(Math.round(y));
    }
    return out;
}

// ---------------------------------------------------------------- canvas ---

/**
 * One strip at authored scale. Every primitive wraps x, which is the whole
 * tiling guarantee: a shape that runs off the right edge comes back on the left.
 * A colour is either [r, g, b] or a function (x, y) -> [r, g, b] | null, called
 * with the UNWRAPPED x so a shape can shade relative to its own centre.
 */
class Layer {
    constructor() {
        this.d = new Uint8Array(W * H * 4);
    }

    px(x, y, c) {
        if (y < 0 || y >= H) return;
        const col = typeof c === 'function' ? c(x, y) : c;
        if (!col) return;
        const i = (y * W + (((x % W) + W) % W)) * 4;
        this.d[i] = col[0]; this.d[i + 1] = col[1]; this.d[i + 2] = col[2]; this.d[i + 3] = 255;
    }

    clear(x, y) {
        if (y < 0 || y >= H) return;
        const i = (y * W + (((x % W) + W) % W)) * 4;
        this.d[i] = this.d[i + 1] = this.d[i + 2] = this.d[i + 3] = 0;
    }

    on(x, y) {
        if (y < 0 || y >= H) return false;
        return this.d[(y * W + (((x % W) + W) % W)) * 4 + 3] !== 0;
    }

    rect(x, y, w, h, c) {
        x = Math.round(x); y = Math.round(y); w = Math.round(w); h = Math.round(h);
        for (let j = y; j < y + h; j++) for (let i = x; i < x + w; i++) this.px(i, j, c);
    }

    /** A pixel disc. The +r*0.8 is the usual trick for a round, not diamond, small circle. */
    disc(cx, cy, r, c) {
        cx = Math.round(cx); cy = Math.round(cy);
        const rr = r * r + r * 0.8;
        const n = Math.ceil(r);
        for (let j = -n; j <= n; j++) for (let i = -n; i <= n; i++) {
            if (i * i + j * j <= rr) this.px(cx + i, cy + j, c);
        }
    }

    /** A one-block ring. */
    ring(cx, cy, r, c) {
        cx = Math.round(cx); cy = Math.round(cy);
        const n = Math.ceil(r) + 1;
        for (let j = -n; j <= n; j++) for (let i = -n; i <= n; i++) {
            if (Math.abs(Math.sqrt(i * i + j * j) - r) < 0.5) this.px(cx + i, cy + j, c);
        }
    }

    /** Bresenham, with an optional thickness drawn downward and rightward. */
    line(x0, y0, x1, y1, c, thick = 1) {
        x0 = Math.round(x0); y0 = Math.round(y0); x1 = Math.round(x1); y1 = Math.round(y1);
        const dx = Math.abs(x1 - x0), dy = -Math.abs(y1 - y0);
        const sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1;
        let err = dx + dy;
        for (;;) {
            for (let a = 0; a < thick; a++) for (let b = 0; b < thick; b++) this.px(x0 + a, y0 + b, c);
            if (x0 === x1 && y0 === y1) break;
            const e2 = 2 * err;
            if (e2 >= dy) { err += dy; x0 += sx; }
            if (e2 <= dx) { err += dx; y0 += sy; }
        }
    }

    /** Scanline polygon fill, sampled at pixel centres. */
    poly(pts, c) {
        let lo = Infinity, hi = -Infinity;
        for (const p of pts) { lo = Math.min(lo, p[1]); hi = Math.max(hi, p[1]); }
        for (let y = Math.floor(lo); y <= Math.ceil(hi); y++) {
            const sy = y + 0.5;
            const xs = [];
            for (let i = 0; i < pts.length; i++) {
                const a = pts[i], b = pts[(i + 1) % pts.length];
                if ((a[1] <= sy && b[1] > sy) || (b[1] <= sy && a[1] > sy)) {
                    xs.push(a[0] + ((sy - a[1]) / (b[1] - a[1])) * (b[0] - a[0]));
                }
            }
            xs.sort((p, q) => p - q);
            for (let i = 0; i + 1 < xs.length; i += 2) {
                for (let x = Math.ceil(xs[i] - 0.5); x < Math.ceil(xs[i + 1] - 0.5); x++) this.px(x, y, c);
            }
        }
    }

    /** Fill every column from its ground height down to the bottom of the strip. */
    below(heights, c) {
        for (let x = 0; x < W; x++) for (let y = heights[x]; y < H; y++) this.px(x, y, c);
    }

    /** First opaque row in a column, or H when the column is empty. */
    top(x) {
        for (let y = 0; y < H; y++) if (this.on(x, y)) return y;
        return H;
    }
}

/**
 * Stepped vertical bands: `stops` is [[row, colour], ...], each colour running
 * from its row down to the next. The first row of every band is a one-block
 * checker of the two neighbours - the only "gradient" the pixel law allows.
 */
function bands(stops) {
    return (x, y) => {
        let k = 0;
        while (k + 1 < stops.length && y >= stops[k + 1][0]) k++;
        if (k > 0 && y === stops[k][0] && ((x + y) & 1)) return stops[k - 1][1];
        return stops[k][1];
    };
}

/** Recolour only what is already drawn, so a detail can never grow a silhouette. */
const inside = (layer, c) => (x, y) => (layer.on(x, y) ? (typeof c === 'function' ? c(x, y) : c) : null);

// ---------------------------------------------------------------- tones ----

/**
 * A layer's working palette: a base pinned to an absolute luminance, with a lit
 * step and two shadow steps either side of it. `hue` is a mix of tokens, `haze`
 * washes it toward the air, `light` is the token the lit step leans to (the
 * world's own light source), and the steps are small on purpose - a background
 * that used the full value range would stop being a background.
 */
function tones(P, { hue, haze, at, light = P.paper, lean = 0.3, step = 0.055, up = P.paper }) {
    // `up` is the token a colour is lifted toward when it has to get lighter.
    // `paper` is warm, which is right for a dawn forest and wrong for ice: a
    // cold world lifts toward its own pale token instead.
    const air = mix(hue, P.sky_bottom, haze);
    const b = toLum(air, at, up, P.ink_world);
    return {
        b,
        l: toLum(mix(b, light, lean), at + step, up, P.ink_world),
        h: toLum(mix(b, light, lean * 1.6), at + step * 2, up, P.ink_world),
        d: toLum(mix(b, P.ink_world, 0.15), at - step, up, P.ink_world),
        dd: toLum(mix(b, P.ink_world, 0.3), at - step * 1.9, up, P.ink_world),
        at,
    };
}

/** An emissive accent, knocked back into the layer it sits on so it glows without shouting. */
const glow = (P, T, token, amount, at, up = P.paper) => toLum(mix(T.b, token, amount), at, up, P.ink_world);

// ============================================================ EMBERWOOD ====
// Dawn is two minutes old: flat gold light from the right, mist on the ground.

function conifer(L, cx, base, h, hw, T, tiers = 3) {
    const tierH = h / tiers;
    for (let i = 0; i < h; i++) {
        const frac = (i + 1) / h;
        const inTier = (i % tierH) / tierH;
        // One tier is a plain spire - all a distant conifer is at this scale.
        const half = tiers === 1
            ? Math.floor((hw + 0.5) * (i / h))
            : Math.floor(hw * (0.25 + 0.75 * frac) * (0.5 + 0.5 * inTier));
        for (let dx = -half; dx <= half; dx++) {
            let c = T.b;
            if (T.l && half > 1 && dx >= Math.ceil(half * 0.45)) c = T.l;
            else if (T.d && half > 1 && dx <= -Math.ceil(half * 0.55)) c = T.d;
            L.px(cx + dx, base - h + i, c);
        }
    }
}

/** A broadleaf crown: overlapping discs, each lit on its sun side and shaded on the other. */
function crown(L, cx, cy, r, T, sun = [0.62, -0.78]) {
    const blobs = [
        [-r * 0.78, r * 0.34, r * 0.68],
        [r * 0.8, r * 0.3, r * 0.7],
        [0, 0, r],
        [r * 0.25, -r * 0.55, r * 0.6],
        [-r * 0.4, -r * 0.3, r * 0.55],
    ];
    blobs.forEach(([dx, dy, rr], k) => {
        const bx = Math.round(cx + dx), by = Math.round(cy + dy);
        // The two back blobs stay unlit, so a crown reads as one mass with a
        // lit shoulder rather than as five separate scales.
        const catches = k >= 2;
        L.disc(bx, by, rr, (x, y) => {
            const u = ((x - bx) * sun[0] + (y - by) * sun[1]) / rr;
            return catches && u > 0.5 ? T.l : u < -0.55 ? T.d : T.b;
        });
    });
}

function emberwood(P, id) {
    const far = new Layer(), mid = new Layer(), near = new Layer();

    // FAR - "flat conifer-silhouette strip in the `far` green, three depth-repeats".
    {
        const R = rng(seedOf(id + 'far'));
        const repeats = [
            { base: 47, amp: 5, cyc: [1, 3], tree: [4, 7], at: 0.672, haze: 0.66, mist: 0.03 },
            { base: 57, amp: 5, cyc: [2, 3], tree: [5, 9], at: 0.622, haze: 0.54, mist: 0.03 },
            { base: 68, amp: 4, cyc: [1, 4], tree: [7, 11], at: 0.572, haze: 0.42, mist: 0.03 },
        ];
        for (const rep of repeats) {
            const T = tones(P, { hue: P.far, haze: rep.haze, at: rep.at });
            const mistTone = toLum(mix(T.b, P.sky_bottom, 0.5), rep.at + rep.mist, P.paper, P.ink_world);
            const ground = terrain(R, rep.base, rep.amp, rep.cyc);
            // Flat, as the bible asks, with dawn mist pooled at the foot of each hill.
            const fill = bands([[0, T.b], [rep.base + rep.amp + 5, mistTone]]);
            far.below(ground, fill);
            let x = 0;
            while (x < W) {
                const h = R.int(rep.tree[0], rep.tree[1]);
                const hw = Math.max(1, Math.round(h * 0.3));
                // A few gaps, so the ridge reads as trees on a hill and not as a saw blade.
                if (R() > 0.14) conifer(far, x, ground[x % W] + 1, h, hw, { b: T.b }, 1);
                x += R.int(2, 5);
            }
        }
    }

    // MID - the tree line: one clumped canopy, and under it a row of trunks you
    // can see the far hills through. The gaps are the point - the hills slide
    // behind the trunks at a different rate, which is the depth cue.
    {
        const R = rng(seedOf(id + 'mid'));
        const T = tones(P, { hue: P.mid, haze: 0.46, at: 0.455, light: P.light, lean: 0.24, step: 0.05 });
        const mist = toLum(mix(T.b, P.sky_bottom, 0.5), 0.52, P.paper, P.ink_world);
        // "Warm rim-light on every trunk": the low sun is to the right.
        const rim = glow(P, T, P.light, 0.42, T.at + 0.045);
        // The ground lightens toward the viewer: dawn mist is what lets a dark
        // crow read in front of a dark wood.
        const floor = terrain(R, 106, 1, [2, 5]);
        mid.below(floor, bands([[0, T.b], [110, toLum(mix(T.b, mist, 0.5), 0.488, P.paper, P.ink_world)], [116, mist]]));
        const trees = [];
        let x = R.int(0, 5);
        while (x < W - 3) {
            const kind = R() > 0.26 ? 'broad' : 'conifer';
            const r = kind === 'broad' ? R.int(7, 12) : R.int(5, 7);
            trees.push({ x: x + (r >> 1), r, kind, lift: R.int(0, 8) });
            x += Math.round(r * (kind === 'broad' ? 1.2 : 1.5)) + R.int(0, 2);
        }
        // Trunks first, so every crown sits in front of its own.
        for (const t of trees) {
            const w = t.kind === 'broad' ? (t.r > 9 ? 4 : 3) : 2;
            const x0 = t.x - (w >> 1);
            mid.rect(x0, 80 - t.lift, w, H, (px) => (px === x0 + w - 1 ? rim : px === x0 ? T.dd : T.d));
            // Root flare into the ground.
            mid.rect(x0 - 1, floor[t.x % W] - 2, w + 2, 3, T.d);
        }
        // A back row of low crowns closes the canopy; the front row gives it its skyline.
        for (let bx = R.int(0, 4); bx < W; bx += R.int(7, 10)) crown(mid, bx, 88 + R.int(-1, 1), R.int(5, 6), { b: T.d, l: T.b, d: T.dd });
        for (const t of [...trees].sort((p, q) => q.lift - p.lift)) {
            if (t.kind === 'broad') crown(mid, t.x, 84 - t.lift - Math.round(t.r * 0.35), t.r, T);
            else conifer(mid, t.x, 92 - t.lift, t.r * 4 + 2, t.r, T, 4);
        }
    }

    // NEAR - three heavy trees (thin / thick / forked) over a low bank of ferns,
    // with the fallen log arch bedded in it.
    //
    // The trees are whole, crown and all, inside rows 27..: the title screen
    // (boot.gd) shows this strip cropped at row 25, and a trunk that ran off the
    // top of the strip would start in mid-air there.
    {
        const R = rng(seedOf(id + 'near'));
        const T = tones(P, { hue: mix(P.mid, P.deep, 0.4), haze: 0.22, at: 0.355, light: P.light, lean: 0.22, step: 0.048 });
        const lichen = toLum(mix(T.b, P.far, 0.7), T.at + 0.1, P.paper, P.ink_world);
        const BANK = 122;

        const rim = glow(P, T, P.light, 0.46, T.at + 0.085);
        const bark = (x0, ww) => (px) => (px === x0 + ww - 1 ? rim : px >= x0 + ww - (ww > 6 ? 2 : 1) ? T.l : px === x0 ? T.dd : T.d);
        const trunk = (cx, w, topY, fork) => {
            const x0 = cx - Math.floor(w / 2);
            near.rect(x0, fork || topY, w, H, bark(x0, w));
            if (fork) {
                // Two limbs leaning apart from the fork.
                for (const dir of [-1, 1]) {
                    const lw = Math.ceil(w * 0.6);
                    for (let y = fork; y >= topY; y--) {
                        const lx = cx + Math.round(((fork - y) * 0.42 + 1) * dir) - Math.floor(lw / 2);
                        near.rect(lx, y, lw, 1, bark(lx, lw));
                    }
                }
            }
            // Root flare where it meets the bank.
            for (let k = 1; k <= 3; k++) near.rect(x0 - k, BANK - 7 + k * 2, w + k * 2, 2, bark(x0 - k, w + k * 2));
            // Bark notches and lichen patches, on the trunk only.
            const from = (fork || topY) + 5;
            for (let n = 0; n < Math.round(w * 1.3); n++) {
                near.rect(x0 + 1 + R.int(0, Math.max(0, w - 3)), R.int(from, BANK - 12), 1, R.int(2, 3), inside(near, T.dd));
            }
            for (let n = 0; n < Math.max(2, Math.round(w * 0.45)); n++) {
                const nx = x0 + R.int(0, Math.max(0, w - 3)), ny = R.int(from, BANK - 16);
                near.rect(nx, ny, 2, 1, inside(near, lichen));
                near.rect(nx + R.int(0, 1), ny + 1, R.int(1, 2), 1, inside(near, lichen));
            }
        };
        const vine = (x, y, len) => {
            for (let k = 0; k < len; k++) {
                near.px(x, y + k, T.d);
                if (k % 3 === 1) near.px(x + (k % 2 ? 1 : -1), y + k, T.b);
            }
            for (let dx = -1; dx <= 1; dx++) near.px(x + dx, y + len, T.b);
        };

        const trees = [
            { x: 30, w: 4, top: 44, crowns: [[0, 41, 9]] },
            { x: 116, w: 8, top: 48, crowns: [[-1, 45, 13]] },
            { x: 200, w: 6, top: 44, fork: 66, crowns: [[-11, 42, 9], [11, 44, 8]] },
        ];
        for (const t of trees) trunk(t.x, t.w, t.top, t.fork);
        for (const t of trees) {
            for (const [dx, cy, r] of t.crowns) {
                crown(near, t.x + dx, cy, r, T);
                vine(t.x + dx - r + 2, cy + Math.round(r * 0.75), R.int(5, 9));
                vine(t.x + dx + r - 3, cy + Math.round(r * 0.8), R.int(4, 10));
            }
        }

        // The bank: low and calm, so the crow stands against the mist behind it.
        const bank = terrain(R, BANK, 1.5, [3, 7]);
        near.below(bank, bands([[0, T.b], [BANK + 5, T.d], [BANK + 11, T.dd]]));
        // The fallen log arch the bible asks for.
        {
            const ax = 74, ay = BANK + 3;
            for (let j = -13; j <= 0; j++) for (let i = -15; i <= 15; i++) {
                const dist = Math.sqrt(i * i * 0.72 + j * j);
                if (dist <= 11.5 && dist >= 7.5) near.px(ax + i, ay + j, dist > 10.2 && i > 2 && j < -3 ? T.l : dist < 8.6 ? T.dd : T.d);
            }
        }
        // Bushes along the crest, then ferns fanning out of them.
        for (let bx = R.int(0, 5); bx < W; bx += R.int(8, 14)) {
            const r = R.int(3, 4);
            const by = bank[bx % W] + 2;
            near.disc(bx, by, r, (x, y) => (((x - bx) * 0.6 - (y - by) * 0.8) / r > 0.6 ? T.l : T.b));
        }
        for (let fx = R.int(3, 9); fx < W; fx += R.int(17, 27)) {
            const fy = bank[fx % W] + 1;
            for (const [dx, lift] of [[-7, 4], [-4, 6], [0, 7], [4, 6], [7, 4]]) {
                // A frond: rises, then droops at the tip.
                const steps = 7;
                for (let k = 0; k <= steps; k++) {
                    const t = k / steps;
                    const x = Math.round(fx + dx * t);
                    const y = Math.round(fy - lift * Math.sin(t * Math.PI * 0.62) * 1.15);
                    near.px(x, y, dx > 3 ? T.l : T.b);
                    if (k > 1 && k < steps) near.px(x, y + 1, T.b);
                }
            }
        }
    }
    return { far, mid, near };
}

// ========================================================= PRISM HOLLOW ====
// "The light in here is not coming from above. It is coming from the walls."

/** A faceted spike: two flat faces either side of a ridge line, tip at (tx, ty). */
function spike(L, x0, x1, baseY, tx, ty, lit, shade, ridge = 0.45) {
    const rx = x0 + (x1 - x0) * ridge;
    L.poly([[x0, baseY], [rx, baseY], [tx, ty]], lit);
    L.poly([[rx, baseY], [x1, baseY], [tx, ty]], shade);
}

/**
 * A crystal prism: a shaft with a pointed tip, split lengthwise into a lit and a
 * shaded facet. `edge`, when given, is the sparse emissive seam between them.
 */
function prism(L, bx, by, deg, len, w, T, edge, glint) {
    const a = (deg * Math.PI) / 180;
    const ux = Math.sin(a), uy = -Math.cos(a);       // along the shaft
    const vx = Math.cos(a), vy = Math.sin(a);        // across it
    const at = (s, d) => [bx + ux * s + vx * d, by + uy * s + vy * d];
    const sh = len * 0.78;
    const half = w / 2;
    const split = -half * 0.15;
    L.poly([at(0, -half), at(sh, -half), at(len, split), at(sh, split), at(0, split)], T.l);
    L.poly([at(0, split), at(sh, split), at(len, split), at(sh, half), at(0, half)], T.d);
    // The tip facet catches a little more.
    L.poly([at(sh, -half), at(len, split), at(sh, split)], T.h);
    if (edge) {
        const p = at(len * 0.34, split), q = at(len * 0.95, split);
        L.line(p[0], p[1], q[0], q[1], inside(L, edge));
    }
    if (glint) {
        const g = at(len * 0.8, split - 0.5);
        L.px(Math.round(g[0]), Math.round(g[1]), inside(L, glint));
    }
}

function prismHollow(P, id) {
    const far = new Layer(), mid = new Layer(), near = new Layer();
    const violet = mix(P.mid, P.secondary, 0.5);

    // FAR - the stalactite ceiling, and under it the far shore and the lake.
    {
        const R = rng(seedOf(id + 'far'));
        const T = tones(P, { hue: violet, haze: 0.3, at: 0.2, light: P.accent, lean: 0.12, step: 0.03 });
        // The ceiling leaves the frame as the rock "sky" itself: its top rows
        // are sky_top, so on a tall viewport there is no edge where the strip ends.
        const roofTop = P.sky_top;
        const roofMid = toLum(mix(T.b, P.sky_top, 0.6), 0.105, P.paper, P.ink_world);
        const roofLow = toLum(mix(T.b, P.sky_top, 0.3), 0.15, P.paper, P.ink_world);
        // Strata follow a slow wave, so the bands read as bedded rock and not as
        // ruled lines - most visible on a tablet, which shows the whole ceiling.
        const warp = terrain(R, 0, 3, [1, 3]);
        const bedded = (stops) => {
            const flat = bands(stops);
            return (x, y) => flat(x, y < 12 ? y : y + warp[((x % W) + W) % W]);
        };
        const rock = bedded([[0, roofTop], [14, roofMid], [30, roofLow], [44, T.d], [58, T.b]]);
        const rockLit = bedded([[0, roofTop], [14, roofMid], [28, T.d], [40, T.b], [54, T.l]]);
        const ceiling = terrain(R, 33, 3, [2, 5]);
        for (let x = 0; x < W; x++) for (let y = 0; y < ceiling[x]; y++) far.px(x, y, rock);
        let x = R.int(0, 4);
        while (x < W - 3) {
            const w = R.int(5, 13);
            const len = Math.round(w * R.range(1.6, 3.4));
            const baseY = ceiling[(x + (w >> 1)) % W] - 1;
            spike(far, x, x + w, baseY, x + w * R.range(0.35, 0.65), baseY + len, rockLit, rock, 0.42);
            x += Math.round(w * R.range(0.55, 1.1));
        }

        // Two columns where a stalactite has met its stalagmite: they tie the
        // ceiling to the floor and give the cavern a middle distance.
        for (const [cx, w] of [[44, 9], [171, 12]]) {
            for (let y = ceiling[cx] - 1; y < 92; y++) {
                const t = (y - 33) / 62;                               // 0 ceiling .. 1 floor
                const waist = 1 - 0.62 * Math.sin(Math.min(1, Math.max(0, t * 1.08)) * Math.PI);
                const half = Math.max(1.2, (w / 2) * waist);
                for (let dx = -Math.round(half); dx <= Math.round(half); dx++) {
                    far.px(cx + dx, y, dx < -half * 0.2 ? rockLit(cx + dx, y) : rock(cx + dx, y));
                }
            }
        }

        // The far shore: a low ridge of small stalagmites, flat and hazy.
        const shore = terrain(R, 86, 2, [2, 3]);
        far.below(shore, T.d);
        for (let sx = R.int(0, 6); sx < W; sx += R.int(6, 12)) {
            const w = R.int(3, 6), h = R.int(4, 12);
            spike(far, sx, sx + w, shore[sx % W] + 1, sx + w / 2, shore[sx % W] - h, T.b, T.d, 0.5);
        }

        // The lake, "reflecting cyan at the very bottom". Kept dark, and broken
        // by reflections and short glints: the bible also forbids a cyan shape
        // that looks standable, so it must never read as one flat bright slab.
        const waterline = 90;
        const lakeA = glow(P, T, P.accent, 0.3, 0.235);
        const lakeB = glow(P, T, P.accent, 0.24, 0.2);
        const lakeC = glow(P, T, P.accent, 0.17, 0.16);
        const glint = glow(P, T, P.accent, 0.5, 0.3);
        const tops = [];
        for (let cx = 0; cx < W; cx++) tops.push(Math.min(waterline, shoreTop(far, cx)));
        const water = bands([[0, lakeA], [waterline + 6, lakeB], [waterline + 14, lakeC]]);
        for (let cx = 0; cx < W; cx++) {
            for (let y = waterline; y < H; y++) far.px(cx, y, water);
            // What stands on the shore is mirrored: shorter, darker, in whole columns.
            const refl = Math.round((waterline - tops[cx]) * 0.55);
            for (let k = 0; k < refl; k++) far.px(cx, waterline + k, k < 6 ? lakeB : lakeC);
        }
        // Glints are short and dim: a long bright cyan dash is a platform's top edge.
        for (let n = 0; n < 22; n++) {
            const gx = R.int(0, W - 1), gy = waterline + 1 + R.int(0, 19);
            far.rect(gx, gy, R.int(2, 4), 1, inside(far, n % 3 === 0 ? glint : lakeA));
        }
    }

    // MID - crystal clusters on a broken rock floor, with sparse emissive seams.
    {
        const R = rng(seedOf(id + 'mid'));
        const T = tones(P, { hue: violet, haze: 0.16, at: 0.125, light: P.accent, lean: 0.1, step: 0.03 });
        // The crystals are the one thing in the cave that holds light, so they
        // get a wider value range than the rock they grow out of.
        const C = tones(P, { hue: mix(violet, P.accent, 0.1), haze: 0.1, at: 0.175, light: P.accent, lean: 0.2, step: 0.055 });
        const cyan = glow(P, C, P.accent, 0.66, 0.4);
        const pink = glow(P, C, P.light, 0.62, 0.33);
        const spark = glow(P, C, P.accent, 0.85, 0.62);
        const floor = terrain(R, 114, 2, [3, 5]);
        const clusters = [
            { x: 24, n: 5, tall: 44 }, { x: 86, n: 3, tall: 24 },
            { x: 140, n: 5, tall: 58 }, { x: 206, n: 4, tall: 36 },
        ];
        for (const cl of clusters) {
            const shards = [];
            for (let k = 0; k < cl.n; k++) {
                const spread = (k / (cl.n - 1) - 0.5) * 2;                 // -1 .. 1
                const deg = spread * 42 + R.range(-5, 5);
                const len = cl.tall * (1 - Math.abs(spread) * 0.5) * R.range(0.82, 1.05);
                shards.push({ deg, len, w: Math.max(5, Math.round(len * R.range(0.26, 0.34))), off: Math.round(spread * 9) });
            }
            // Outer, shorter shards behind; the tall ones in front.
            shards.sort((a, b) => a.len - b.len);
            shards.forEach((sh, k) => {
                // Sparse on purpose: the tallest shard of each cluster carries a
                // cyan seam, and one of the others a magenta one.
                const tallest = k === shards.length - 1;
                const second = k === shards.length - 3;
                prism(mid, cl.x + sh.off, floor[cl.x] + 4, sh.deg, sh.len, sh.w, C,
                    tallest ? cyan : second ? pink : null, tallest ? spark : null);
            });
            // Rubble the cluster grows out of.
            for (let k = -2; k <= 2; k++) {
                const w = R.int(5, 8), h = R.int(2, 5);
                spike(mid, cl.x + k * 5 - 3, cl.x + k * 5 - 3 + w, floor[cl.x] + 4, cl.x + k * 5 + R.range(-1, 2), floor[cl.x] + 1 - h, T.l, T.d, 0.5);
            }
        }
        mid.below(floor, bands([[0, T.b], [120, T.d], [127, T.dd]]));
        // Loose shards on the floor between clusters.
        for (let sx = R.int(0, 9); sx < W; sx += R.int(9, 17)) {
            const w = R.int(3, 5), h = R.int(3, 8);
            spike(mid, sx, sx + w, floor[sx % W] + 1, sx + w * R.range(0.2, 0.8), floor[sx % W] - h, C.b, T.d, 0.4);
        }
    }

    // NEAR - "foreground stalagmites, dark silhouette only, 15% coverage".
    {
        const R = rng(seedOf(id + 'near'));
        const T = tones(P, { hue: mix(P.mid, P.deep, 0.5), haze: 0.05, at: 0.075, light: P.accent, lean: 0.1, step: 0.02 });
        const floor = terrain(R, 126, 2, [2, 5]);
        near.below(floor, bands([[0, T.b], [132, T.d]]));
        const stones = [
            [14, 9, 20], [40, 6, 9], [62, 12, 30], [84, 5, 7], [117, 8, 15], [128, 5, 8],
            [158, 7, 11], [186, 11, 25], [198, 6, 12], [226, 6, 9],
        ];
        for (const [sx, w, h] of stones) {
            const base = floor[sx % W] + 2;
            near.poly([[sx - w / 2, base], [sx + w / 2, base], [sx + w * 0.22, base - h * 0.45], [sx + R.range(-0.6, 0.6), base - h], [sx - w * 0.28, base - h * 0.4]], T.b);
        }
    }
    return { far, mid, near };
}

/** The far shore's own top in a column, ignoring the ceiling that hangs above it. */
function shoreTop(L, x) {
    for (let y = 72; y < H; y++) if (L.on(x, y)) return y;
    return H;
}

// =========================================================== SUGARSTORM ====
// Carnival at night. The only world lit from below: every mass is lightest at its foot.

const FONT = {
    H: ['101', '101', '111', '101', '101'],
    O: ['111', '101', '101', '101', '111'],
    R: ['110', '101', '110', '101', '101'],
    M: ['10001', '11011', '10101', '10001', '10001'],
    A: ['010', '101', '111', '101', '101'],
    N: ['1001', '1101', '1011', '1001', '1001'],
};

/** A sagging string between two points, as the row each column of it sits on. */
function catenary(x0, y0, x1, y1, sag) {
    const out = [];
    for (let x = x0; x <= x1; x++) {
        const t = (x - x0) / (x1 - x0);
        out.push([x, Math.round(y0 + (y1 - y0) * t + Math.sin(t * Math.PI) * sag)]);
    }
    return out;
}

function sugarstorm(P, id) {
    const far = new Layer(), mid = new Layer(), near = new Layer();

    // FAR - the fairground skyline: the wheel, a coaster, towers.
    {
        const R = rng(seedOf(id + 'far'));
        const T = tones(P, { hue: P.far, haze: 0.5, at: 0.285, light: P.primary, lean: 0.3, step: 0.04 });
        const bulb = glow(P, T, P.accent, 0.6, 0.5);
        const lit = bands([[0, T.b], [92, T.l]]);                     // glow rising off the midway
        const ground = terrain(R, 97, 1, [2, 5]);
        far.below(ground, lit);

        // The coaster: one long lift hill and two camelbacks on a trestle.
        const track = [];
        for (let x = 4; x <= 96; x++) {
            const t = (x - 4) / 92;
            const y = 95 - 30 * Math.pow(Math.sin(Math.min(1, t * 2.1) * Math.PI * 0.5), 2) * (t < 0.476 ? 1 : 0)
                - (t >= 0.476 ? 30 * Math.pow(Math.cos((t - 0.476) * Math.PI * 2.86), 2) * (1 - (t - 0.476) * 1.15) : 0);
            track.push([x, Math.round(y)]);
        }
        for (let k = 0; k < track.length; k++) {
            const [x, y] = track[k];
            far.px(x, y, T.b); far.px(x, y + 1, T.b);
            if (k > 0 && Math.abs(track[k - 1][1] - y) > 1) {
                for (let yy = Math.min(track[k - 1][1], y); yy <= Math.max(track[k - 1][1], y); yy++) far.px(x, yy, T.b);
            }
            if (x % 6 === 0) for (let yy = y + 2; yy < ground[x % W]; yy++) far.px(x, yy, T.d);
            // Cross-bracing between the bents, only where the trestle is tall.
            if (x % 6 === 3 && ground[x % W] - y > 10) far.px(x, y + 2 + ((ground[x % W] - y) >> 1), T.d);
        }

        // The ferris wheel, in the bible's own `far` purple.
        const cx = 178, cy = 61, rad = 27;
        for (const dir of [-1, 1]) far.line(cx, cy, cx + dir * 13, 98, T.d, 2);
        far.ring(cx, cy, rad, T.b);
        far.ring(cx, cy, rad - 4, T.d);
        for (let k = 0; k < 12; k++) {
            const a = (k / 12) * Math.PI * 2 + 0.13;
            const ex = cx + Math.cos(a) * rad, ey = cy + Math.sin(a) * rad;
            far.line(cx, cy, ex, ey, T.d);
            // A gondola hanging under each rim joint, with one lit window.
            const gx = Math.round(ex) - 1, gy = Math.round(ey) + 1;
            far.rect(gx, gy, 3, 3, T.b);
            far.px(gx + 1, gy + 1, k % 3 === 0 ? bulb : T.l);
        }
        far.disc(cx, cy, 2, T.l);

        // Towers and small tents along the midway, each with a pennant.
        const towers = [[108, 4, 30], [122, 3, 20], [136, 4, 14], [224, 5, 34], [234, 3, 22]];
        for (const [tx, w, h] of towers) {
            const base = ground[tx % W];
            far.rect(tx, base - h, w, h, lit);
            for (let k = 0; k <= w / 2 + 1; k++) far.rect(tx - 1 + k, base - h - 1 - k * 2, w + 2 - k * 2, 2, T.b);
            far.rect(tx + (w >> 1), base - h - w - 7, 1, 5, T.d);
            far.rect(tx + (w >> 1) + 1, base - h - w - 7, 2, 2, T.l);
            for (let wy = base - h + 3; wy < base - 4; wy += 6) far.px(tx + 1 + ((wy >> 1) % Math.max(1, w - 2)), wy, bulb);
        }
        for (const [tx, hw] of [[30, 9], [58, 7], [84, 8], [150, 7], [212, 8]]) {
            const base = ground[tx % W];
            for (let k = 0; k <= hw; k++) far.rect(tx - k, base - (hw - k) - 3, k * 2 + 1, 1, k % 4 < 2 ? T.b : T.l);
            far.rect(tx - hw, base - 3, hw * 2 + 1, 3, T.l);
            far.rect(tx, base - hw - 7, 1, 4, T.d);
        }
    }

    // MID - big tops, the helter-skelter, and the HÖRMANN sign.
    {
        const R = rng(seedOf(id + 'mid'));
        const T = tones(P, { hue: P.mid, haze: 0.42, at: 0.205, light: P.primary, lean: 0.34, step: 0.042 });
        const warm = glow(P, T, P.accent, 0.7, 0.56);
        const teal = glow(P, T, P.light, 0.6, 0.42);
        const door = glow(P, T, P.accent, 0.4, 0.36);
        const floor = terrain(R, 109, 1, [2, 3]);
        mid.below(floor, bands([[0, T.d], [113, T.b], [121, T.l]]));

        const flag = (x, y, c) => {
            mid.rect(x, y - 6, 1, 6, T.d);
            mid.rect(x + 1, y - 6, 3, 1, c); mid.rect(x + 1, y - 5, 2, 1, c);
        };

        // A big top: a swooping striped roof, a scalloped valance, a striped wall
        // that brightens toward the ground, and a lit doorway.
        const bigTop = (cx, peak, eave, hw, stripes) => {
            const base = floor[cx % W] + 1;
            for (let y = peak; y < eave; y++) {
                const t = (y - peak) / (eave - peak);
                const half = Math.round(2 + (hw - 2) * Math.pow(t, 1.55));
                for (let dx = -half; dx <= half; dx++) {
                    const k = Math.floor(((dx / (half + 0.5)) * 0.5 + 0.5) * stripes);
                    mid.px(cx + dx, y, k % 2 ? T.b : T.d);
                }
            }
            for (let dx = -hw; dx <= hw; dx++) {
                const k = Math.floor(((dx / (hw + 0.5)) * 0.5 + 0.5) * stripes);
                const stripe = k % 2;
                // Valance scallops: two rows, every other block dropped.
                mid.px(cx + dx, eave, stripe ? T.l : T.b);
                if ((dx + hw) % 4 !== 3) mid.px(cx + dx, eave + 1, stripe ? T.l : T.b);
                if (Math.abs(dx) > hw - 2) continue;
                for (let y = eave + 2; y < base; y++) {
                    const low = y > base - 7;
                    mid.px(cx + dx, y, stripe ? (low ? T.l : T.b) : (low ? T.b : T.d));
                }
            }
            // Doorway: warm light inside.
            const dh = Math.min(10, base - eave - 5);
            for (let y = base - dh; y < base; y++) {
                const half = y < base - dh + 2 ? 1 + (y - (base - dh)) : 3;
                for (let dx = -half; dx <= half; dx++) mid.px(cx + dx, y, Math.abs(dx) === half ? T.dd : y > base - 4 ? warm : door);
            }
            flag(cx, peak, T.l);
        };
        bigTop(56, 58, 86, 31, 9);
        bigTop(214, 72, 92, 20, 7);

        // The helter-skelter: a tapering tower with the slide wound round it.
        {
            const cx = 104, top = 52, base = floor[cx] + 1;
            for (let y = top; y < base; y++) {
                const half = Math.round(4 + ((y - top) / (base - top)) * 4);
                const turn = ((y + 3) % 9);
                for (let dx = -half - 1; dx <= half + 1; dx++) {
                    // The slide is a band that climbs left to right and overhangs the wall.
                    const onSlide = ((y * 1 + dx * 0.9) % 9 + 9) % 9 < 2.6;
                    if (Math.abs(dx) > half) { if (onSlide && turn < 4) mid.px(cx + dx, y, T.l); continue; }
                    mid.px(cx + dx, y, onSlide ? T.l : dx > half - 2 ? T.dd : T.d);
                }
            }
            for (let k = 0; k <= 6; k++) mid.rect(cx - 6 + k, top - 1 - k, 13 - k * 2, 1, k % 2 ? T.b : T.l);
            flag(cx, top - 7, T.h);
            mid.px(cx - 1, top + 6, warm); mid.px(cx + 1, top + 22, warm); mid.px(cx - 2, top + 38, warm);
        }

        // The sign. "Self-referential signage is exactly right for a carnival."
        {
            const word = ['H', 'O', 'R', 'M', 'A', 'N', 'N'];
            const width = word.reduce((a, ch) => a + FONT[ch][0].length + 1, -1);
            const x0 = 124, y0 = 80;
            mid.rect(x0 + 3, y0 + 11, 2, floor[x0] - y0, T.d);
            mid.rect(x0 + width, y0 + 11, 2, floor[x0] - y0, T.d);
            mid.rect(x0, y0, width + 4, 12, T.dd);
            let lx = x0 + 2;
            for (const ch of word) {
                const glyph = FONT[ch];
                glyph.forEach((row, j) => [...row].forEach((bit, i) => { if (bit === '1') mid.px(lx + i, y0 + 5 + j, warm); }));
                // The umlaut: two dots above the O.
                if (ch === 'O') { mid.px(lx, y0 + 3, warm); mid.px(lx + 2, y0 + 3, warm); }
                lx += glyph[0].length + 1;
            }
            for (let bx = x0 + 1; bx < x0 + width + 4; bx += 4) mid.px(bx, y0 + 11, teal);
        }

        // Stalls filling the gaps along the midway.
        for (const [sx, w] of [[6, 12], [164, 12], [180, 10]]) {
            const base = floor[sx % W] + 1;
            for (let dx = 0; dx < w; dx++) {
                mid.px(sx + dx, base - 9, dx % 4 < 2 ? T.b : T.d);
                mid.px(sx + dx, base - 8, dx % 4 < 2 ? T.b : T.d);
                if (dx % 2 === 0) mid.px(sx + dx, base - 7, dx % 4 < 2 ? T.b : T.d);
                if (dx > 0 && dx < w - 1) for (let y = base - 6; y < base; y++) mid.px(sx + dx, y, y > base - 4 ? T.l : T.d);
            }
            mid.px(sx + 3, base - 5, warm); mid.px(sx + w - 4, base - 5, teal);
        }

        // Bulb strings between the high points - bulbs only, the wire is implied.
        const strung = [[56, 52, 104, 45, 8], [104, 45, 214, 66, 13], [214, 66, 296, 52, 10]];
        for (const [x0, y0, x1, y1, sag] of strung) {
            for (const [x, y] of catenary(x0, y0, x1, y1, sag)) {
                if (x % 4 === 0) mid.px(x, y, (x >> 2) % 2 ? teal : warm);
            }
        }
    }

    // NEAR - stall roofs along the bottom, lamp posts, and the bunting.
    {
        const R = rng(seedOf(id + 'near'));
        const T = tones(P, { hue: mix(P.far, P.deep, 0.35), haze: 0.12, at: 0.12, light: P.primary, lean: 0.3, step: 0.03 });
        const pink = glow(P, T, P.primary, 0.6, 0.3);
        const aqua = glow(P, T, P.light, 0.55, 0.27);
        const lamp = glow(P, T, P.accent, 0.6, 0.4);
        const floor = terrain(R, 123, 1, [2, 5]);
        near.below(floor, bands([[0, T.b], [128, T.l]]));
        // Awnings: striped, scalloped, never one long flat edge.
        let x = R.int(0, 3);
        while (x < W - 6) {
            const w = R.int(12, 20), h = R.int(4, 8);
            const base = floor[x % W] + 1;
            for (let dx = 0; dx < w; dx++) {
                // A pitched canvas roof: striped, and scalloped along its lower edge.
                const peak = Math.round((1 - Math.abs(dx - (w - 1) / 2) / ((w - 1) / 2)) * 4);
                const stripe = (dx >> 1) % 2;
                for (let y = base - h - peak; y < base - h + 2; y++) near.px(x + dx, y, stripe ? T.l : T.b);
                if (dx % 4 !== 3) near.px(x + dx, base - h + 2, stripe ? T.l : T.b);
                if (dx > 0 && dx < w - 1) for (let y = base - h + 3; y < base; y++) near.px(x + dx, y, T.d);
            }
            // A pennant on the ridge pole.
            near.rect(x + (w >> 1), base - h - 8, 1, 4, T.b);
            near.rect(x + (w >> 1) + 1, base - h - 8, 2, 1, T.l);
            x += w + R.int(3, 9);
        }
        // Lamp posts, and the bunting strung between their heads.
        const posts = [22, 102, 182];
        for (const px of posts) {
            near.rect(px, 38, 1, floor[px] - 38, T.b);
            near.rect(px - 1, 118, 3, 8, T.b);
            near.disc(px, 36, 2, lamp);
            near.px(px, 36, glow(P, T, P.accent, 0.8, 0.55));
        }
        for (let k = 0; k < posts.length; k++) {
            const x0 = posts[k], x1 = k + 1 < posts.length ? posts[k + 1] : posts[0] + W;
            const run = catenary(x0, 40, x1, 40, 7);
            for (const [bx, by] of run) {
                near.px(bx, by, T.l);
                const slot = (bx - x0) % 7;
                if (bx - x0 < 3 || x1 - bx < 3 || slot > 4) continue;
                // A pennant: five blocks at the string, three under it, one at the point.
                const flagTone = Math.floor((bx - x0) / 7) % 2 ? pink : aqua;
                near.px(bx, by + 1, flagTone);
                if (slot >= 1 && slot <= 3) near.px(bx, by + 2, flagTone);
                if (slot === 2) near.px(bx, by + 3, flagTone);
            }
        }
    }
    return { far, mid, near };
}

// ========================================================== GEYSERWORKS ====
// Icelandic basalt with a foundry bolted onto it. Heat comes up from below.

function geyserworks(P, id) {
    const far = new Layer(), mid = new Layer(), near = new Layer();
    const rustHue = mix(P.primary, P.mid, 0.45);

    // FAR - hexagonal basalt columns, rusted pipework bolted across them.
    {
        const R = rng(seedOf(id + 'far'));
        const T = tones(P, { hue: P.far, haze: 0.4, at: 0.27, light: P.light, lean: 0.18, step: 0.036 });
        const rust = toLum(mix(T.b, P.primary, 0.5), 0.31, P.paper, P.ink_world);
        const rustDark = toLum(mix(T.b, P.primary, 0.4), 0.22, P.paper, P.ink_world);
        const ember = glow(P, T, P.light, 0.55, 0.4);
        const furnace = glow(P, T, P.light, 0.34, 0.3);
        const warmth = glow(P, T, P.light, 0.18, 0.285);
        // Three cliffs of columns with rubble between: an envelope the column
        // tops step along, never a smooth curve.
        const envelope = (x) => {
            const t = x / W;
            const cliff = Math.max(0, Math.sin(t * Math.PI * 2 * 3 + 0.9));
            return 86 - Math.pow(cliff, 0.7) * (34 + 12 * Math.sin(t * Math.PI * 2 + 2.2));
        };
        let x = 0;
        while (x < W) {
            const w = Math.min(W - x, R.int(3, 5));
            const topY = Math.round(envelope(x + w / 2) + R.range(-5, 5));
            const glowY = 90;
            for (let dx = 0; dx < w; dx++) {
                for (let y = topY; y < H; y++) {
                    // Hex cap: the top row loses its corners.
                    if (y === topY && w > 3 && (dx === 0 || dx === w - 1)) continue;
                    let c = dx === 0 ? T.l : dx === w - 1 ? T.dd : T.d;
                    if (dx > 0 && dx < w - 1) c = T.b;
                    if (y === topY + (w > 3 ? 1 : 0) && dx > 0 && dx < w - 1) c = T.l;
                    // Furnace light climbing the foot of the cliff.
                    if (y >= glowY && dx > 0 && dx < w - 1) c = y < glowY + 5 ? (y === glowY && ((x + dx) & 1) ? c : warmth) : (y === glowY + 5 && ((x + dx) & 1) ? warmth : furnace);
                    far.px(x + dx, y, c);
                }
            }
            // A cooling crack across a column, here and there.
            if (R() > 0.55 && topY < 78) far.rect(x + 1, topY + R.int(5, 20), Math.max(1, w - 2), 1, T.d);
            x += w;
        }
        // Pipework: two runs bolted across the faces, flanged, with a riser between.
        for (const [py, from, to] of [[64, 18, 132], [76, 96, 226]]) {
            for (let px = from; px <= to; px++) {
                if (!far.on(px, py)) continue;
                far.px(px, py, rust); far.px(px, py + 1, rustDark);
                if ((px - from) % 13 === 0) { far.px(px, py - 1, rust); far.px(px, py + 2, rustDark); }
            }
        }
        for (let y = 64; y <= 76; y++) { far.px(110, y, inside(far, rust)); far.px(111, y, inside(far, rustDark)); }
        // Two distant stacks, each trailing smoke the colour of the sky above it.
        const smoke = toLum(mix(T.b, P.sky_top, 0.55), 0.19, P.paper, P.ink_world);
        for (const [sx, topY] of [[70, 38], [166, 30]]) {
            far.rect(sx, topY, 3, 60, T.d);
            far.rect(sx, topY, 1, 60, T.b);
            far.rect(sx - 1, topY, 5, 2, T.b);
            far.px(sx + 1, topY - 1, ember);
            let px = sx + 2, py = topY - 4;
            for (const r of [2, 3, 3, 4, 3, 2]) { far.disc(px, py, r, smoke); px += r + 2; py -= r > 3 ? 1 : 2; }
        }
    }

    // MID - the plant: boilers, riveted tanks, stacks, a gauge, a gantry with chains.
    {
        const R = rng(seedOf(id + 'mid'));
        const T = tones(P, { hue: P.mid, haze: 0.2, at: 0.178, light: P.light, lean: 0.22, step: 0.036 });
        const heat = glow(P, T, P.light, 0.72, 0.46);
        const hot = glow(P, T, P.accent, 0.85, 0.6);
        const floor = terrain(R, 110, 1, [2, 3]);
        mid.below(floor, bands([[0, T.b], [118, T.d], [126, T.dd]]));

        // A vertical cylinder: lit left, shadowed right, seam bands with rivets.
        const drum = (x0, topY, w, baseY, seamEvery = 7) => {
            for (let y = topY; y < baseY; y++) for (let dx = 0; dx < w; dx++) {
                let c = dx < Math.max(1, Math.round(w * 0.2)) ? T.l : dx >= w - Math.max(1, Math.round(w * 0.28)) ? T.dd : T.b;
                if ((y - topY) % seamEvery === seamEvery - 1) c = dx % 2 ? T.dd : T.d;
                mid.px(x0 + dx, y, c);
            }
        };
        const dome = (x0, topY, w) => {
            const r = w / 2;
            for (let j = 0; j < Math.ceil(r * 0.7); j++) {
                const half = Math.round(Math.sqrt(Math.max(0, 1 - Math.pow(1 - (j + 0.5) / (r * 0.7), 2))) * r);
                for (let dx = -half; dx < half; dx++) mid.px(Math.round(x0 + r) + dx, topY - Math.ceil(r * 0.7) + j, dx < -half * 0.4 ? T.l : dx > half * 0.45 ? T.dd : T.b);
            }
        };
        /** A stack with a flared mouth and the heat standing over it. */
        const stack = (x0, topY, w, baseY) => {
            drum(x0, topY, w, baseY, 9);
            mid.rect(x0 - 1, topY, w + 2, 2, T.b);
            mid.rect(x0, topY - 1, w, 1, heat);
            for (let dx = 1; dx < w - 1; dx++) mid.px(x0 + dx, topY - 1, hot);
            // Heat standing over the mouth: a short stepped flame, not a haze.
            for (let k = 0; k < 3; k++) for (let dx = 1 + k; dx < w - 1 - k; dx++) mid.px(x0 + dx, topY - 2 - k, k === 0 ? hot : heat);
            mid.px(x0 + (w >> 1), topY - 2 - Math.min(3, w >> 1), heat);
        };

        // Boiler house.
        drum(10, 76, 20, floor[10] + 1);
        dome(10, 76, 20);
        mid.rect(17, 99, 6, 6, T.dd);
        mid.rect(18, 100, 4, 4, heat); mid.rect(19, 101, 2, 2, hot);
        stack(34, 46, 6, floor[34] + 1);

        // A spherical tank on legs, with its seam and a pressure gauge.
        {
            const cx = 70, cy = 86, r = 13;
            mid.rect(cx - 9, cy + 8, 2, floor[cx] - cy - 6, T.d);
            mid.rect(cx + 8, cy + 8, 2, floor[cx] - cy - 6, T.dd);
            mid.line(cx - 8, cy + 20, cx + 8, cy + 12, T.d);
            mid.disc(cx, cy, r, (x, y) => {
                const u = ((x - cx) * -0.65 + (y - cy) * -0.76) / r;
                if (y === cy + 1) return (x & 1) ? T.dd : T.d;
                return u > 0.5 ? T.l : u < -0.35 ? T.dd : T.b;
            });
            mid.disc(cx + 22, cy - 8, 4, T.d);
            mid.ring(cx + 22, cy - 8, 4, T.l);
            mid.line(cx + 22, cy - 8, cx + 24, cy - 10, heat);
            mid.rect(cx + 12, cy - 8, 7, 1, T.d);
            mid.rect(cx + 22, cy - 4, 1, floor[cx] - cy + 4, T.d);
        }

        // The gantry: a catwalk on lattice legs, chains hanging from it.
        {
            const x0 = 104, x1 = 158, deck = 80;
            for (let px = x0; px <= x1; px++) {
                mid.px(px, deck, T.b); mid.px(px, deck + 1, T.d);
                if ((px - x0) % 4 === 0) { mid.px(px, deck - 1, T.d); mid.px(px, deck - 2, T.d); mid.px(px, deck - 3, T.d); }
                mid.px(px, deck - 4, (px & 1) ? T.d : null);
            }
            for (const lx of [x0 + 2, x0 + 26, x1 - 6]) {
                mid.rect(lx, deck + 2, 1, floor[lx] - deck, T.d);
                mid.rect(lx + 4, deck + 2, 1, floor[lx] - deck, T.dd);
                for (let y = deck + 2; y < floor[lx] - 3; y += 8) {
                    mid.line(lx, y, lx + 4, y + 4, T.d);
                    mid.line(lx + 4, y + 4, lx, y + 8, T.dd);
                }
            }
            for (const [chx, len] of [[x0 + 12, 13], [x0 + 18, 8], [x1 - 14, 16]]) {
                for (let k = 0; k < len; k++) if (k % 2 === 0) mid.px(chx, deck + 2 + k, T.b);
                mid.rect(chx - 1, deck + 2 + len, 3, 2, T.d);
            }
        }

        // The tall stacks and a horizontal tank, tied together with pipes.
        stack(166, 40, 8, floor[166] + 1);
        stack(180, 58, 5, floor[180] + 1);
        {
            const x0 = 194, y0 = 88, w = 34, h = 13;
            for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) {
                const cut = (j < 2 || j > h - 3) ? (j === 0 || j === h - 1 ? 3 : 1) : 0;
                if (i < cut || i >= w - cut) continue;
                let c = j < 3 ? T.l : j > h - 5 ? T.dd : T.b;
                if (i % 9 === 4) c = j % 2 ? T.dd : T.d;
                mid.px(x0 + i, y0 + j, c);
            }
            mid.rect(x0 + 5, y0 + h, 2, floor[x0] - y0 - h + 1, T.d);
            mid.rect(x0 + w - 7, y0 + h, 2, floor[x0] - y0 - h + 1, T.dd);
            mid.rect(x0 + 15, y0 - 5, 3, 5, T.d);
            mid.rect(x0 + 14, y0 - 6, 5, 1, T.b);
            mid.px(x0 + 16, y0 - 7, heat);
        }
        // Pipe runs: boiler to tank, tank to gantry, stack to stack.
        for (const [px0, px1, py] of [[30, 58, 92], [84, 104, 96], [174, 194, 94]]) {
            for (let px = px0; px <= px1; px++) {
                if (mid.on(px, py)) continue;
                mid.px(px, py, T.b); mid.px(px, py + 1, T.dd);
                if ((px - px0) % 8 === 3) { mid.px(px, py - 1, T.b); mid.px(px, py + 2, T.dd); }
            }
        }
        // Two floor vents, glowing.
        for (const vx of [92, 236]) {
            mid.rect(vx, floor[vx % W] - 5, 4, 6, T.d);
            mid.rect(vx - 1, floor[vx % W] - 6, 6, 1, T.b);
            mid.px(vx + 1, floor[vx % W] - 7, hot); mid.px(vx + 2, floor[vx % W] - 7, heat);
            mid.px(vx + 1, floor[vx % W] - 9, heat);
        }
    }

    // NEAR - "a foreground pipe crossing the lower frame", on basalt rubble.
    {
        const R = rng(seedOf(id + 'near'));
        const T = tones(P, { hue: mix(rustHue, P.deep, 0.5), haze: 0.06, at: 0.1, light: P.light, lean: 0.2, step: 0.024 });
        const heat = glow(P, T, P.light, 0.7, 0.36);
        // Rubble: short basalt stubs, stepped, never a level run.
        let x = 0;
        while (x < W) {
            const w = Math.min(W - x, R.int(3, 6));
            const topY = 129 + R.int(-1, 1);
            for (let dx = 0; dx < w; dx++) for (let y = topY; y < H; y++) {
                near.px(x + dx, y, y >= 134 ? T.d : dx === 0 ? T.l : T.b);
            }
            x += w;
        }
        // The pipe. Round-shaded (the highlight is a band INSIDE it, not a rim
        // on its top edge) and broken every few blocks by a flange or a vent, so
        // it cannot be mistaken for something to stand on.
        const py = 119, ph = 6;
        for (let px = 0; px < W; px++) {
            const flange = px % 22 < 2;
            for (let j = flange ? -2 : 0; j < ph + (flange ? 2 : 0); j++) {
                let c = j === 1 || j === 2 ? T.l : j >= ph - 2 ? T.dd : T.b;
                if (flange) c = px % 22 === 0 ? T.b : T.d;
                near.px(px, py + j, c);
            }
            // Stanchions down to the rubble.
            if (px % 44 === 11 || px % 44 === 12) for (let y = py + ph; y < 131; y++) near.px(px, y, px % 44 === 11 ? T.b : T.dd);
        }
        // Vent stubs standing off the pipe, one of them lit, and a valve wheel.
        for (const [vx, h, live] of [[36, 9, true], [124, 6, false], [170, 11, true], [214, 5, false]]) {
            near.rect(vx, py - h, 3, h, T.b);
            near.rect(vx + 2, py - h, 1, h, T.dd);
            near.rect(vx - 1, py - h - 1, 5, 1, T.b);
            if (live) { near.px(vx + 1, py - h - 2, heat); near.px(vx, py - h - 3, T.l); near.px(vx + 2, py - h - 4, T.l); }
        }
        near.ring(80, py - 4, 3, T.b);
        near.rect(80, py - 4, 1, 4, T.b);
        near.rect(78, py - 4, 5, 1, T.b);
    }
    return { far, mid, near };
}

// ========================================================= AURORA SPIRE ====
// The finale goes quieter: fewer objects, more sky, the longest sightlines.

/** A sharp ice spire: a lit face and a shadowed face meeting on one hard ridge. */
function iceSpire(L, cx, base, h, w, lean, T) {
    const tip = [cx + lean, base - h];
    const ridge = cx + w * 0.12;
    L.poly([[cx - w / 2, base], [ridge, base], tip], T.l);
    L.poly([[ridge, base], [cx + w / 2, base], tip], T.d);
    // A second, shorter shard leaning off its shoulder.
    const sx = cx + w * 0.42;
    L.poly([[sx - w * 0.2, base], [sx + w * 0.1, base], [sx + w * 0.16 + lean, base - h * 0.46]], T.b);
    L.poly([[sx + w * 0.1, base], [sx + w * 0.34, base], [sx + w * 0.16 + lean, base - h * 0.46]], T.dd);
}

/** A cloud deck: billowing puffs, lit along their tops by the aurora, flat and dark below. */
function cloudBank(L, R, base, T, puff = [3, 6], lit = 2) {
    // Drawn on a scratch strip first: the deck's top line must come from its
    // own puffs, not from whatever spire or island already stands in the layer.
    const scratch = new Layer();
    let x = R.int(0, 4);
    while (x < W + 4) {
        const r = R.int(puff[0], puff[1]);
        // Big puffs stand proud of the deck; small ones sit down in it.
        const lift = r > (puff[0] + puff[1]) / 2 ? R.int(1, 4) : R.int(-2, 1);
        scratch.disc(x, base + r - lift, r + 1, T.b);
        x += Math.round(r * R.range(1.1, 2.0));
    }
    for (let cx = 0; cx < W; cx++) {
        const top = Math.min(scratch.top(cx), base + puff[1] + 1);
        for (let y = top; y < H; y++) {
            const depth = y - top;
            let c = T.d;
            if (depth === 0 && T.h) c = T.h;
            else if (depth < lit) c = T.l;
            else if (depth < lit + 5) c = T.b;
            else if (depth === lit + 5 && ((cx + y) & 1)) c = T.b;
            L.px(cx, y, c);
        }
    }
}

function auroraSpire(P, id) {
    const far = new Layer(), mid = new Layer(), near = new Layer();
    const ice = mix(P.mid, P.ground_shadow, 0.35);

    // FAR - "the peaks of Geyserworks visible far below, tiny and smoking".
    {
        const R = rng(seedOf(id + 'far'));
        const T = tones(P, { hue: P.mid, haze: 0.55, at: 0.325, light: P.accent, lean: 0.1, step: 0.028, up: P.ground_lit });
        const smoke = toLum(mix(T.b, P.ground_shadow, 0.4), 0.4, P.ground_lit, P.ink_world);
        // The last world, seen from above: a low dark range poking through cloud.
        const range = terrain(R, 103, 2, [2, 5]);
        far.below(range, T.d);
        for (const [px, hw, h] of [[52, 13, 13], [88, 8, 8], [176, 15, 15]]) {
            for (let j = 0; j < h; j++) {
                const half = Math.round(2 + (hw - 2) * Math.pow((j + 1) / h, 1.25));
                for (let dx = -half; dx <= half; dx++) far.px(px + dx, 104 - h + j, dx < -half * 0.2 ? T.b : T.d);
            }
            // A cut-off crater and a thread of smoke leaning downwind.
            let sx = px, sy = 104 - h - 2;
            for (let k = 0; k < 9; k++) {
                far.px(sx, sy, smoke); if (k > 3) far.px(sx + 1, sy, smoke);
                if (k > 6) far.px(sx + 2, sy - 1, smoke);
                sx += k % 2; sy -= 1;
            }
        }
        // Basalt stubs between the cones - the Geyserworks signature, miniature.
        for (let bx = R.int(0, 4); bx < W; bx += R.int(9, 19)) {
            const w = R.int(2, 3), h = R.int(2, 5);
            far.rect(bx, range[bx % W] - h, w, h + 2, T.d);
        }
        // The far cloud deck everything stands in.
        cloudBank(far, R, 105, { b: T.b, l: T.l, d: T.d }, [3, 6], 1);
    }

    // MID - floating basalt islands, the stairs to nowhere, and the ice spires.
    {
        const R = rng(seedOf(id + 'mid'));
        const T = tones(P, { hue: ice, haze: 0.3, at: 0.262, light: P.accent, lean: 0.16, step: 0.04, up: P.ground_lit });
        const rock = tones(P, { hue: P.far, haze: 0.3, at: 0.225, light: P.accent, lean: 0.1, step: 0.032, up: P.ground_lit });
        const grass = glow(P, rock, P.accent, 0.32, 0.3, P.ground_lit);
        const glint = glow(P, T, P.accent, 0.5, 0.46, P.ground_lit);

        const island = (cx, topY, hw, depth, extras) => {
            // Underside: hanging basalt columns, longest in the middle.
            for (let dx = -hw; dx <= hw; dx += 1) {
                const col = Math.floor((dx + hw) / 3);
                const edge = 1 - Math.abs(dx) / (hw + 1);
                const jitter = ((col * 7 + cx) % 5) - 2;
                const len = Math.max(2, Math.round(depth * Math.pow(edge, 0.8) + jitter));
                const face = (dx + hw) % 3;
                for (let j = 0; j < len; j++) mid.px(cx + dx, topY + 2 + j, face === 0 ? rock.l : face === 2 ? rock.dd : rock.d);
            }
            // Top: uneven turf, dim - a bright flat cap would read as a platform.
            for (let dx = -hw - 1; dx <= hw + 1; dx++) {
                const bump = ((dx * 5 + cx * 3) % 7 + 7) % 7 < 2 ? -1 : 0;
                mid.px(cx + dx, topY + bump, grass);
                mid.px(cx + dx, topY + 1 + bump, (dx & 1) ? grass : rock.b);
                mid.px(cx + dx, topY + 1, rock.b);
                mid.px(cx + dx, topY + 2, rock.b);
            }
            // Trailing roots.
            for (const [rx, len] of extras.roots) {
                let x = cx + rx;
                for (let j = 0; j < len; j++) {
                    mid.px(x, topY + 3 + Math.round(depth * (1 - Math.abs(rx) / (hw + 1)) * 0.8) + j, rock.d);
                    if (j % 4 === 3) x += rx > 0 ? 1 : -1;
                }
            }
        };

        // The large island, with the long stone stair climbing off its edge.
        island(62, 74, 24, 17, { roots: [[-15, 9], [-4, 14], [9, 11], [18, 6]] });
        for (let s = 0; s < 15; s++) {
            mid.rect(82 + s * 2, 72 - s * 2, 3, 2, s % 2 ? rock.b : rock.l);
            mid.px(82 + s * 2, 74 - s * 2, rock.d);
        }
        iceSpire(mid, 52, 74, 30, 9, -1, T);
        mid.px(51, 52, glint);
        // The small island, higher and further right.
        island(184, 58, 13, 10, { roots: [[-6, 7], [5, 10]] });
        iceSpire(mid, 186, 58, 15, 6, 1, T);

        // The spires that give the world its name, rising out of the cloud sea.
        iceSpire(mid, 132, 118, 70, 15, 2, T);
        mid.px(133, 62, glint); mid.px(131, 78, glint);
        iceSpire(mid, 228, 118, 44, 11, -2, T);
        mid.px(226, 84, glint);
        iceSpire(mid, 14, 118, 26, 8, 1, T);
        // Cloud tops catch the sky as a brighter BLUE. Aurora green on a dark
        // mound is a grassy hill, and a pale grey rim reads as warm against navy.
        const cloud = tones(P, { hue: ice, haze: 0.3, at: 0.215, light: P.primary, lean: 0.5, step: 0.04, up: P.ground_lit });
        cloudBank(mid, R, 113, { b: cloud.b, l: cloud.l, d: cloud.d }, [4, 8], 1);
    }

    // NEAR - the cloud sea, so every gap looks like it drops forever.
    {
        const R = rng(seedOf(id + 'near'));
        const T = tones(P, { hue: mix(P.mid, P.far, 0.5), haze: 0.1, at: 0.165, light: P.primary, lean: 0.55, step: 0.04, up: P.ground_lit });
        cloudBank(near, R, 121, { b: T.b, l: T.l, h: T.h, d: T.d }, [5, 10], 2);
    }
    return { far, mid, near };
}

// ----------------------------------------------------------------- output --

const WORLDS = {
    emberwood,
    prism_hollow: prismHollow,
    sugarstorm,
    geyserworks,
    aurora_spire: auroraSpire,
};

const FILES = ['far', 'mid', 'near'];

async function png(layer, path) {
    await mkdir(path.slice(0, path.lastIndexOf('/')), { recursive: true });
    await sharp(Buffer.from(layer.d.buffer), { raw: { width: W, height: H, channels: 4 } })
        .resize(W * SCALE, H * SCALE, { kernel: 'nearest' })
        .png({ compressionLevel: 9 }).toFile(path);
}

/** Mean luminance of what a layer actually drew where the layers overlap. */
function meanLum(layer) {
    let sum = 0, n = 0;
    // The lower half only: that is where the three strips stack and have to
    // separate. Above it a layer is alone against the sky (a cave ceiling, a
    // tree crown) and its value there is a different question.
    for (let i = (H >> 1) * W * 4; i < W * H * 4; i += 4) {
        if (!layer.d[i + 3]) continue;
        sum += lum([layer.d[i], layer.d[i + 1], layer.d[i + 2]]);
        n++;
    }
    return n ? sum / n : 0;
}

/**
 * The contract the game and the brand hold the strips to, checked on every run
 * so a retuned palette or a new shape cannot quietly break it.
 */
function audit(id, layers, P) {
    const problems = [];
    const means = FILES.map((f) => meanLum(layers[f]));
    // Aerial perspective, as a number: each layer is darker than the one behind
    // it, by enough that the three cannot merge into one mass.
    const MIN_STEP = 0.025;
    if (!(means[0] - means[1] >= MIN_STEP && means[1] - means[2] >= MIN_STEP)) {
        problems.push(`layers do not step down far > mid > near by ${MIN_STEP} (${means.map((v) => v.toFixed(3)).join(' / ')})`);
    }
    // game.gd::_paint_valley samples the near strip's bottom-left pixel and
    // floods everything under the horizon with it: the bottom row must be one colour.
    const near = layers.near;
    const row = (H - 1) * W * 4;
    for (let x = 1; x < W; x++) {
        for (let k = 0; k < 4; k++) if (near.d[row + x * 4 + k] !== near.d[row + k]) { problems.push('near bottom row is not one colour'); x = W; break; }
    }
    for (const f of FILES) {
        const L = layers[f];
        // Solid at the horizon: a hole in the last row is sky showing under the world.
        for (let x = 0; x < W; x++) if (!L.on(x, H - 1)) { problems.push(`${f} has a hole on the horizon row`); break; }
        // A hard pixel edge is alpha 0 or 255 and nothing else.
        for (let i = 3; i < W * H * 4; i += 4) if (L.d[i] !== 0 && L.d[i] !== 255) { problems.push(`${f} has a soft pixel`); break; }
    }
    return { means, problems };
}

/** A flat composite over the sky at 16:9, for looking at shapes before booting the game. */
async function preview(id, layers, P, dir, scroll) {
    const VW = 960, VH = 540, horizon = Math.round(VH * 0.86);
    const out = Buffer.alloc(VW * VH * 3);
    const valley = [layers.near.d[(H - 1) * W * 4], layers.near.d[(H - 1) * W * 4 + 1], layers.near.d[(H - 1) * W * 4 + 2]];
    const rates = [0.10, 0.25, 0.45];
    for (let y = 0; y < VH; y++) for (let x = 0; x < VW; x++) {
        let c = y >= horizon ? valley : mix(P.sky_top, P.sky_bottom, y / (VH - 1));
        FILES.forEach((f, k) => {
            const sy = y - (horizon - H * SCALE);
            if (sy < 0 || sy >= H * SCALE) return;
            const ax = Math.floor((((x + Math.round(scroll * rates[k])) % VW) + VW) % VW / SCALE);
            const i = (Math.floor(sy / SCALE) * W + ax) * 4;
            if (layers[f].d[i + 3]) c = [layers[f].d[i], layers[f].d[i + 1], layers[f].d[i + 2]];
        });
        const o = (y * VW + x) * 3;
        out[o] = c[0]; out[o + 1] = c[1]; out[o + 2] = c[2];
    }
    await mkdir(dir, { recursive: true });
    await sharp(out, { raw: { width: VW, height: VH, channels: 3 } }).png().toFile(`${dir}/${id}_preview_${scroll}.png`);
}

const args = process.argv.slice(2);
const previewDir = args.includes('--preview') ? args[args.indexOf('--preview') + 1] : null;

const themes = readdirSync('godot/data/themes').filter((f) => f.endsWith('.json')).sort();
let failed = false;
const wanted = {};
console.log(`parallax strips (${W * SCALE}x${H * SCALE}, nearest-upscaled from ${W}x${H}):`);
for (const file of themes) {
    const theme = JSON.parse(await readFile(`godot/data/themes/${file}`, 'utf8'));
    const id = theme.id;
    const draw = WORLDS[id];
    if (!draw) {
        // A world with no strips keeps the plain sky gradient (game.gd), so a new
        // theme is not an error here - it is a place nobody has drawn yet.
        console.log(`  ${id.padEnd(14)} no scene drawn for this world yet - skipped`);
        continue;
    }
    const P = Object.fromEntries(Object.entries(theme.palette).map(([k, v]) => [k, hex(v)]));
    const layers = draw(P, id);
    const { means, problems } = audit(id, layers, P);
    for (const f of FILES) {
        const path = `assets/parallax/${id}_${f}.png`;
        await png(layers[f], `godot/${path}`);
        // Every strip has to be a registered sprite, not a path a script builds at
        // runtime: ARCHITECTURE.md rule 7, enforced by godot/tools/check_assets.py.
        wanted[`parallax_${id}_${f}`] = { class: 'parallax', path, frames: 1, fps: 0.0, loop: false, anim: 'idle' };
    }
    if (previewDir) for (const scroll of [0, 1500]) await preview(id, layers, P, previewDir, scroll);
    console.log(`  ${id.padEnd(14)} sky ${lum(P.sky_bottom).toFixed(2)} -> ${means.map((v) => v.toFixed(2)).join(' / ')}`);
    for (const p of problems) { console.error(`    FAIL ${id}: ${p}`); failed = true; }
}

// The registry is shared with every other sprite in the game, so it is only
// rewritten when one of this tool's entries is missing or different - a normal
// regeneration leaves the file untouched, byte for byte. Entries for strips
// this tool does not draw are left alone: deleting them would orphan their PNGs.
const REGISTRY = 'godot/data/registries/sprite_registry.json';
const registry = JSON.parse(await readFile(REGISTRY, 'utf8'));
let changed = 0;
for (const [key, entry] of Object.entries(wanted)) {
    if (JSON.stringify(registry.sprites[key]) !== JSON.stringify(entry)) { registry.sprites[key] = entry; changed++; }
}
if (changed) {
    // Whatever indent the file already uses, so the diff is the entries and nothing else.
    const indent = (/^([ \t]+)"/m.exec(await readFile(REGISTRY, 'utf8')) || [null, '  '])[1];
    await writeFile(REGISTRY, JSON.stringify(registry, null, indent) + '\n');
    console.log(`  registered ${changed} strip(s) in ${REGISTRY}`);
} else {
    console.log(`  registry already lists all ${Object.keys(wanted).length} strips - not rewritten`);
}
if (failed) process.exit(1);
