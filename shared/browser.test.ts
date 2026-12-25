import { describe, expect, test } from "bun:test";
import {
  BESIDE_AHEAD,
  BESIDE_DROP,
  BESIDE_RIGHT,
  CURSOR_FALLBACK_Y,
  PANEL_CLEARANCE,
  PANEL_WALL_MARGIN,
  besidePose,
  checkBrowserUrl,
  fitPanel,
  panelCorners,
  panelNormal,
  panelRight,
  placePose,
  yawFacing,
} from "./browser";
import { DEFAULT_ROOM, type Vec3 } from "./coords";

const room = DEFAULT_ROOM; // 4 x 2.5 x 4
const size = { width: 1, height: 0.65 };
const table = { name: "Table 2", kind: "table", x: 1, y: 0.36, z: 2, w: 1.2, h: 0.72, d: 0.8 };

/** Horizontal unit direction from a to b. */
function dir(a: Vec3, b: Vec3): Vec3 {
  const l = Math.hypot(b.x - a.x, b.z - a.z);
  return { x: (b.x - a.x) / l, y: 0, z: (b.z - a.z) / l };
}

describe("panel frame", () => {
  test("yaw 0 faces the front of the room (−z), π/2 faces +x; right is the reader's right", () => {
    const n0 = panelNormal(0);
    expect(n0.x).toBeCloseTo(0);
    expect(n0.z).toBeCloseTo(-1);
    expect(panelRight(0).x).toBeCloseTo(1);
    const n1 = panelNormal(Math.PI / 2);
    expect(n1.x).toBeCloseTo(1);
    expect(n1.z).toBeCloseTo(0);
    // Facing +x, a reader looks along −x; their right is +z.
    expect(panelRight(Math.PI / 2).z).toBeCloseTo(1);
  });

  test("yawFacing turns the normal toward the target; null straight above", () => {
    const p = { x: 2, y: 1, z: 2 };
    for (const t of [{ x: 2, y: 1, z: 0 }, { x: 3, y: 0, z: 2 }, { x: 1, y: 2, z: 3.5 }, { x: 0.5, y: 1, z: 1 }]) {
      const n = panelNormal(yawFacing(p, t)!);
      const d = dir(p, t);
      expect(n.x).toBeCloseTo(d.x);
      expect(n.z).toBeCloseTo(d.z);
    }
    expect(yawFacing(p, { x: 0.5, y: 1, z: 1 })!).toBeGreaterThanOrEqual(0);
    expect(yawFacing(p, { x: 2, y: 3, z: 2 })).toBeNull();
  });

  test("corners: bottom-left, bottom-right, top-right, top-left", () => {
    const c = panelCorners({ pos: { x: 2, y: 1, z: 2 }, yaw: 0, ...size });
    expect(c[0]).toEqual({ x: 1.5, y: 0.675, z: 2 });
    expect(c[2]!.x).toBeCloseTo(2.5);
    expect(c[2]!.y).toBeCloseTo(1.325);
  });
});

describe("fitPanel", () => {
  test("keeps the side edges off the walls whatever the yaw", () => {
    const a = fitPanel({ x: 0, y: 1.2, z: 2 }, 0, size, room, []);
    expect(a.x).toBeCloseTo(0.5 + PANEL_WALL_MARGIN);
    // Turned side-on to the left wall (facing +x) it can come close to it in x but not in z.
    const b = fitPanel({ x: 0, y: 1.2, z: 3.99 }, Math.PI / 2, size, room, []);
    expect(b.x).toBeCloseTo(PANEL_WALL_MARGIN);
    expect(b.z).toBeCloseTo(4 - 0.5 - PANEL_WALL_MARGIN);
    // A room narrower than the panel: centred.
    expect(fitPanel({ x: 0.1, y: 1, z: 1 }, 0, size, { width: 0.8, height: 2.5, depth: 4 }, []).x).toBeCloseTo(0.4);
  });

  test("bottom above the floor, top below the ceiling", () => {
    expect(fitPanel({ x: 2, y: 0, z: 2 }, 0, size, room, []).y).toBeCloseTo(PANEL_CLEARANCE + 0.325);
    expect(fitPanel({ x: 2, y: 9, z: 2 }, 0, size, room, []).y).toBeCloseTo(2.5 - PANEL_CLEARANCE - 0.325);
  });

  test("over a table (any part of it) the bottom edge clears the table top", () => {
    const onTop = fitPanel({ x: 1, y: 0.72, z: 2 }, 0, size, room, [table]);
    expect(onTop.y - 0.325).toBeCloseTo(0.72 + PANEL_CLEARANCE);
    // Only its right end over the table (table spans x 0.4..1.6): still lifted.
    const edge = fitPanel({ x: 2.0, y: 0.5, z: 2 }, 0, size, room, [table]);
    expect(edge.y - 0.325).toBeCloseTo(0.72 + PANEL_CLEARANCE);
    // Clear of the table: only the floor rule.
    expect(fitPanel({ x: 2.6, y: 0.5, z: 2 }, 0, size, room, [table]).y).toBe(0.5);
    // Already above: unchanged.
    expect(fitPanel({ x: 1, y: 1.4, z: 2 }, 0, size, room, [table]).y).toBe(1.4);
  });
});

describe("besidePose (browser.open)", () => {
  test("0.8 m ahead, 0.55 m to the right, 0.15 m below the eyes, facing the head", () => {
    const head = { pos: { x: 2, y: 1.6, z: 0.5 }, forward: { x: 0, y: -0.2, z: 0.98 } };
    const p = besidePose(head, { x: 0, y: 0, z: 0 }, size, room, []);
    expect(p.pos.x).toBeCloseTo(2 + BESIDE_RIGHT);
    expect(p.pos.y).toBeCloseTo(1.6 - BESIDE_DROP);
    expect(p.pos.z).toBeCloseTo(0.5 + BESIDE_AHEAD);
    const n = panelNormal(p.yaw);
    const d = dir(p.pos, head.pos);
    expect(n.x).toBeCloseTo(d.x);
    expect(n.z).toBeCloseTo(d.z);
  });

  test("right follows the head: looking +x, right is −z", () => {
    const head = { pos: { x: 1, y: 1.5, z: 2 }, forward: { x: 1, y: 0, z: 0 } };
    const p = besidePose(head, { x: 0, y: 0, z: 0 }, size, room, []);
    expect(p.pos.x).toBeCloseTo(1 + BESIDE_AHEAD);
    expect(p.pos.z).toBeCloseTo(2 - BESIDE_RIGHT);
    // Looking −z (toward the front wall), right is −x.
    const q = besidePose({ pos: { x: 2, y: 1.5, z: 3 }, forward: { x: 0, y: 0, z: -1 } }, { x: 0, y: 0, z: 0 }, size, room, []);
    expect(q.pos.x).toBeCloseTo(2 - BESIDE_RIGHT);
    expect(q.pos.z).toBeCloseTo(3 - BESIDE_AHEAD);
  });

  test("kept inside the room and above a table under it", () => {
    // Standing near the right wall looking +z: the right-hand spot is outside the room.
    const head = { pos: { x: 3.8, y: 1.6, z: 0.5 }, forward: { x: 0, y: 0, z: 1 } };
    const p = besidePose(head, { x: 0, y: 0, z: 0 }, size, room, []);
    for (const c of panelCorners({ ...p, ...size })) {
      expect(c.x).toBeLessThanOrEqual(4 - PANEL_WALL_MARGIN + 1e-9);
      expect(c.x).toBeGreaterThanOrEqual(PANEL_WALL_MARGIN - 1e-9);
    }
    // Sitting low next to a table: lifted so the bottom edge clears its top.
    const low = { pos: { x: 0.45, y: 0.9, z: 1.2 }, forward: { x: 0, y: 0, z: 1 } };
    const q = besidePose(low, { x: 0, y: 0, z: 0 }, size, room, [table]);
    expect(q.pos.y - 0.325).toBeGreaterThanOrEqual(0.72 + PANEL_CLEARANCE - 1e-9);
  });

  test("looking straight down counts as facing +z", () => {
    const p = besidePose({ pos: { x: 2, y: 1.6, z: 1 }, forward: { x: 0, y: -1, z: 0 } }, { x: 0, y: 0, z: 0 }, size, room, []);
    expect(p.pos.z).toBeCloseTo(1 + BESIDE_AHEAD);
    expect(p.pos.x).toBeCloseTo(2 + BESIDE_RIGHT);
  });

  test("without a head pose: in front of the cursor, facing the front of the room", () => {
    const p = besidePose(null, { x: 1.5, y: 0.4, z: 2 }, size, room, []);
    expect(p).toEqual({ pos: { x: 1.5, y: CURSOR_FALLBACK_Y, z: 1.7 }, yaw: 0 });
  });
});

describe("placePose (browser.place)", () => {
  test("turns to face the head; without a head keeps the yaw", () => {
    const head = { x: 2, y: 1.6, z: 0.5 };
    const p = placePose({ x: 3, y: 1.2, z: 3 }, head, 0, size, room, []);
    expect(p.pos).toEqual({ x: 3, y: 1.2, z: 3 });
    const n = panelNormal(p.yaw);
    const d = dir(p.pos, head);
    expect(n.x).toBeCloseTo(d.x);
    expect(n.z).toBeCloseTo(d.z);
    expect(placePose({ x: 3, y: 1.2, z: 3 }, null, 1.25, size, room, []).yaw).toBe(1.25);
  });

  test("a target on a wall comes off the wall; on a table top stands above it", () => {
    const head = { x: 2, y: 1.6, z: 1 };
    // Pointing at the far wall (z = 4): the panel faces back toward the head and stays inside.
    const w = placePose({ x: 2, y: 1.4, z: 4 }, head, 0, size, room, []);
    for (const c of panelCorners({ ...w, ...size })) expect(c.z).toBeLessThanOrEqual(4 - PANEL_WALL_MARGIN + 1e-9);
    expect(panelNormal(w.yaw).z).toBeCloseTo(-1);
    // Pointing at the right wall (x = 4), head to the left: faces −x and sits just inside the wall.
    const r = placePose({ x: 4, y: 1.4, z: 1 }, head, 0, size, room, []);
    expect(panelNormal(r.yaw).x).toBeCloseTo(-1);
    expect(r.pos.x).toBeCloseTo(4 - PANEL_WALL_MARGIN);
    // Pointing at a table top.
    const t = placePose({ x: 1, y: 0.72, z: 2 }, head, 0, size, room, [table]);
    expect(t.pos.y - 0.325).toBeCloseTo(0.72 + PANEL_CLEARANCE);
  });
});

describe("checkBrowserUrl", () => {
  test("http and https only, parsed to an href", () => {
    expect(checkBrowserUrl(" https://www.google.com ")).toEqual({ ok: true, url: "https://www.google.com/" });
    expect(checkBrowserUrl("http://localhost:3000/a?b=1#c")).toEqual({ ok: true, url: "http://localhost:3000/a?b=1#c" });
    expect(checkBrowserUrl("https://www.google.com/search?q=%E5%8C%97%E4%BA%AC")).toMatchObject({ ok: true });
    for (const bad of ["file:///etc/passwd", "javascript:alert(1)", "ftp://x.org", "about:blank", "data:text/html,hi"]) {
      expect(checkBrowserUrl(bad)).toEqual({ ok: false, reason: "Only http and https addresses can be opened" });
    }
    expect(checkBrowserUrl("apple.com")).toMatchObject({ ok: false });
    expect(checkBrowserUrl("   ")).toEqual({ ok: false, reason: "Empty address" });
  });

  test("at most 2048 characters", () => {
    const long = "https://example.com/" + "a".repeat(2048);
    expect(checkBrowserUrl(long)).toEqual({ ok: false, reason: "Address too long: 2048 characters at most" });
    expect(checkBrowserUrl("https://example.com/" + "a".repeat(2000))).toMatchObject({ ok: true });
  });
});
