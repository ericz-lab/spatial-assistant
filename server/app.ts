// The state server: one Bun.serve() that holds the room state and accepts
// WebSocket clients at /ws?role=console|headset. `/` answers with a short
// plain-text status so a person (or the Mac app) can see it is up.

import type { BunRequest, Server, ServerWebSocket } from "bun";
import { WS_PATH, parseClientMessage, type Role, type RoomState, type ServerMessage } from "../shared/protocol";
import { PHYSICS_DT, Physics } from "./physics";
import { initialFollowFilter, stepFollow } from "./follow";
import { PoseSourcePicker, poseHasHands } from "./poseSource";
import { applyLayout, layoutChanged, layoutOf, loadLayout, saveLayout } from "./persist";
import { applyMessage, clearHeadsetPose, createInitialState, defaultMakeId, fitIntoRoom, presentPlacements, setConsoleCount, setHeadsetCount } from "./state";
import { applyScene, loadScene, saveScene, sceneChanged, sceneOf } from "./scene";
import { decodeFrame, parseBrowserInput } from "../shared/browserMirror";
import { surfaceAt } from "../shared/coords";
import { diceLines, propsLine } from "./props";
import { ImageStore, handleList, handleUpload } from "./images";
import { MeshStore, handleMeshUpload, meshLine } from "./mesh";
import { takenCounts, type TowerState } from "../shared/tower";

/** headset.pose-driven broadcasts are throttled to this interval (~20 Hz). */
export const POSE_BROADCAST_MS = 50;
/** While cubes are moving, physics-driven broadcasts go out at this interval (~30 Hz). */
export const PHYSICS_BROADCAST_MS = 33;
/** Layout writes wait this long after the last change, so a scan's burst of landmark.add makes one write. */
export const LAYOUT_SAVE_DEBOUNCE_MS = 300;
/** A scene change is written this long after it (not on every physics step). */
export const SCENE_SAVE_DELAY_MS = 1000;
/** While things still move the write waits for them to rest, but never longer than this after the first change. */
export const SCENE_SAVE_MAX_WAIT_MS = 10000;
/** The bubble text clears itself this long after the last non-empty bubble.set. */
export const BUBBLE_MS = 5000;

interface SocketData {
  role: Role;
  /** Set on open for every connection; used to tell headsets apart. */
  id: number;
}

export interface AppOptions {
  port?: number;
  hostname?: string;
  log?: (line: string) => void;
  /** Clock in ms for the pose-source rule and follow mode (tests); defaults to performance.now(). */
  now?: () => number;
  /**
   * Where the room layout (room, layerCount, landmarks) is saved and loaded from.
   * Undefined: nothing is loaded or saved (tests).
   */
  layoutFile?: string;
  /** How long the bubble text stays up (tests); defaults to BUBBLE_MS. */
  bubbleMs?: number;
  /** Where uploaded pictures are kept (server/images.ts). Undefined: in memory only (tests). */
  imagesDir?: string;
  /** Where the room mesh is kept (server/mesh.ts). Undefined: in memory only (tests). */
  meshFile?: string;
  /**
   * Where the things placed in the room (cubes, trees, props, dice, chess, tower, undo history) are saved and
   * loaded from (server/scene.ts). Undefined: nothing is loaded or saved (tests).
   */
  sceneFile?: string;
}

export interface App {
  server: Server<SocketData>;
  getState(): RoomState;
  /** Stop the physics loop and pending broadcasts but keep the HTTP server (used on hot reload). */
  stopLoops(): void;
  stop(): Promise<void>;
}

const TOPIC = "state";
/** Consoles subscribe to the headset's browser pictures (binary frames, shared/browserMirror.ts). */
const FRAME_TOPIC = "browser-frame";
/** Headsets subscribe to the consoles' input for the page (browser.click etc.). */
const INPUT_TOPIC = "browser-input";

/** The tower line of the / page, e.g. "Tower: playing, ai to move, taken human 1 ai 0". */
export function towerLine(state: RoomState): string {
  const t = state.tower;
  if (!t) return "Tower: none";
  const c = takenCounts(t);
  const taken = `taken human ${c.human} ai ${c.ai}`;
  if (t.status !== "playing") return `Tower: ${t.status} (${t.endReason ?? "fell"}), ${taken}`;
  return `Tower: playing, ${t.turn} to move${t.phase === "idle" ? "" : ` (${t.phase})`}, ${taken}`;
}

/**
 * The tree lines of the / page: "Trees: none", or "Trees: 2" and one line per tree, e.g.
 * "Tree 1: at (2.70, 0.00, 2.00) on the floor, 1.50 m, 7 balls, 5 lights, lights on, star on".
 */
export function treeLines(state: RoomState): string[] {
  if (state.trees.length === 0) return ["Trees: none"];
  const n = (k: number, w: string) => `${k} ${w}${k === 1 ? "" : "s"}`;
  return [
    `Trees: ${state.trees.length}`,
    ...state.trees.map((t) => {
      const lights = t.ornaments.filter((o) => o.kind === "light").length;
      const s = t.base.y > 1e-6 ? surfaceAt(state.landmarks, t.base.x, t.base.z) : null;
      const at = `(${t.base.x.toFixed(2)}, ${t.base.y.toFixed(2)}, ${t.base.z.toFixed(2)}) ${s ? `on ${s.name}` : "on the floor"}`;
      return `${t.name}: at ${at}, ${t.height.toFixed(2)} m, ${n(t.ornaments.length - lights, "ball")}, ${n(lights, "light")}, lights ${t.lights}, star ${t.star ? "on" : "off"}`;
    }),
  ];
}

/** The browser line of the / page, e.g. "Browser: Google — https://www.google.com/ (panel 1.00 x 0.65 m, seq 1)". */
export function browserLine(state: RoomState): string {
  const b = state.browser;
  if (!b) return "Browser: none";
  return `Browser: ${b.title === "" ? "(loading)" : b.title} — ${b.url} (panel ${b.width.toFixed(2)} x ${b.height.toFixed(2)} m, seq ${b.seq})`;
}

/** The decor line of the / page, e.g. "Decor: 3 on the walls, 5 pictures stored". */
export function decorLine(state: RoomState, pictures: number): string {
  const n = state.decor.length;
  return `Decor: ${n === 0 ? "none" : `${n} on the walls`}, ${pictures} picture${pictures === 1 ? "" : "s"} stored`;
}

export function startApp(opts: AppOptions = {}): App {
  const log = opts.log ?? (() => {});
  let state = createInitialState();
  let images: ImageStore;
  try {
    images = new ImageStore(opts.imagesDir);
    if (opts.imagesDir !== undefined) log(`pictures in ${opts.imagesDir}: ${images.count}`);
  } catch (e) {
    log(`cannot use ${opts.imagesDir} for pictures (${e instanceof Error ? e.message : String(e)}); keeping them in memory`);
    images = new ImageStore();
  }
  const layoutFile = opts.layoutFile;
  if (layoutFile !== undefined) {
    const saved = loadLayout(layoutFile);
    if (saved) {
      state = applyLayout(state, saved);
      const r = saved.room;
      log(`layout loaded from ${layoutFile}: room ${r.width}x${r.height}x${r.depth} m, ${saved.layerCount} layers, ${saved.landmarks.length} landmarks`);
    } else {
      log(`no saved layout at ${layoutFile}, using the default room`);
    }
  }
  const mesh = new MeshStore(opts.meshFile);
  if (opts.meshFile !== undefined) {
    const info = mesh.load(state.room, log);
    if (info) {
      state = { ...state, mesh: info };
      log(`room mesh loaded from ${opts.meshFile}: ${info.vertices} vertices, ${info.triangles} triangles`);
    }
  }
  const sceneFile = opts.sceneFile;
  if (sceneFile !== undefined) {
    const saved = loadScene(sceneFile);
    if (saved) {
      // Refitted into the loaded room (as room.set does: trees stand on what is under them now, cubes and props
      // inside the walls), and the undo history kept only for what came back.
      state = presentPlacements(fitIntoRoom(applyScene(state, saved), state.room));
      log(
        `scene loaded from ${sceneFile}: ${state.objects.length} cubes, ${state.trees.length} trees, ${state.props.length} props, `
          + `${state.dice.length} dice sets, chess ${state.chess ? "yes" : "no"}, tower ${state.tower ? "yes" : "no"}, ${state.placements.length} placements`,
      );
    } else {
      log(`no saved scene at ${sceneFile}, the room starts empty`);
    }
  }
  let layoutTimer: ReturnType<typeof setTimeout> | null = null;
  let layoutDirty = false;
  let sceneTimer: ReturnType<typeof setTimeout> | null = null;
  /** When the first unsaved scene change happened (performance.now()), or null when everything is written. */
  let sceneDirtySince: number | null = null;
  /** The newest tower with nobody moving a block: what is saved while a block is held or sliding. */
  let settledTower: TowerState | null = state.tower;

  function writeLayout() {
    if (layoutTimer) clearTimeout(layoutTimer);
    layoutTimer = null;
    if (!layoutDirty || layoutFile === undefined) return;
    layoutDirty = false;
    try {
      saveLayout(layoutFile, layoutOf(state));
    } catch (e) {
      log(`saving the layout to ${layoutFile} failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  }

  /** Call wherever `state` is replaced: schedules a (debounced) write when room, layers or landmarks changed. */
  function noteLayout(prev: RoomState, next: RoomState) {
    noteScene(prev, next);
    if (layoutFile === undefined || !layoutChanged(prev, next)) return;
    layoutDirty = true;
    if (layoutTimer) clearTimeout(layoutTimer);
    layoutTimer = setTimeout(writeLayout, LAYOUT_SAVE_DEBOUNCE_MS);
  }

  /** Write the scene now, or (unless forced) later when things are still moving and the wait is not too long yet. */
  function writeScene(force: boolean) {
    if (sceneTimer) clearTimeout(sceneTimer);
    sceneTimer = null;
    if (sceneDirtySince === null || sceneFile === undefined) return;
    if (!force && physics.anyAwake() && performance.now() - sceneDirtySince < SCENE_SAVE_MAX_WAIT_MS) {
      sceneTimer = setTimeout(() => writeScene(false), SCENE_SAVE_DELAY_MS);
      return;
    }
    sceneDirtySince = null;
    try {
      saveScene(sceneFile, sceneOf(state, settledTower));
    } catch (e) {
      log(`saving the scene to ${sceneFile} failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  }

  /** One write at most every SCENE_SAVE_DELAY_MS, however often the physics moves things. */
  function noteScene(prev: RoomState, next: RoomState) {
    if (next.tower !== prev.tower && (next.tower === null || next.tower.phase === "idle")) settledTower = next.tower;
    if (sceneFile === undefined || !sceneChanged(prev, next)) return;
    sceneDirtySince ??= performance.now();
    sceneTimer ??= setTimeout(() => writeScene(false), SCENE_SAVE_DELAY_MS);
  }

  /** Ids are made fresh for every new thing; one already in the room (loaded from disk) is never made again. */
  function makeId(prefix: string): string {
    const used = (id: string) =>
      state.objects.some((o) => o.id === id) || state.landmarks.some((l) => l.id === id) || state.props.some((p) => p.id === id)
      || state.dice.some((d) => d.id === id) || state.decor.some((d) => d.id === id)
      || state.trees.some((t) => t.id === id || t.ornaments.some((o) => o.id === id));
    let id = defaultMakeId(prefix);
    while (used(id)) id = defaultMakeId(prefix);
    return id;
  }
  const now = opts.now ?? (() => performance.now());
  /** The headset connection holding a tower block (its close releases the block). */
  let towerHolder: number | null = null;
  /** Open headset connections, oldest first (their position + 1 is the number on the / page). */
  const headsets: number[] = [];
  /** Open console connections. */
  let consoles = 0;
  /**
   * The headset's latest browser picture, as received (relayed, never stored on disk or logged), so a console
   * that connects later has a picture at once. Dropped when the browser closes or the last headset goes.
   */
  let latestFrame: Uint8Array | null = null;
  const poseSource = new PoseSourcePicker<number>();
  let nextId = 1;
  /** Follow-mode smoothing state, kept beside the room state (not broadcast). */
  let followFilter = initialFollowFilter();
  let lastBroadcast = 0;
  let pendingTimer: ReturnType<typeof setTimeout> | null = null;
  const physics = new Physics();
  // Bodies for what was loaded (tables and seats first, so nothing restored on them falls through).
  physics.sync(state);
  let bubbleTimer: ReturnType<typeof setTimeout> | null = null;

  /** Every bubble.set restarts the countdown, also when the text is the same as before. */
  function restartBubbleTimer() {
    if (bubbleTimer) clearTimeout(bubbleTimer);
    bubbleTimer = null;
    if (state.bubble === "") return;
    bubbleTimer = setTimeout(() => {
      bubbleTimer = null;
      setState({ ...state, bubble: "" }, 0);
    }, opts.bubbleMs ?? BUBBLE_MS);
  }

  function poseSourceLine(): string {
    if (headsets.length < 2) return "";
    const id = poseSource.current;
    const i = id === null ? -1 : headsets.indexOf(id);
    if (i < 0) return `Pose source: none yet (waiting for a headset to send a pose)\n`;
    const why = poseSource.currentHasHands ? "has hand tracking" : "no hands seen";
    return `Pose source: headset ${i + 1} of ${headsets.length} (${why})\n`;
  }

  const snapshot = (): string => JSON.stringify({ type: "state", state } satisfies ServerMessage);

  function broadcastNow() {
    if (pendingTimer) {
      clearTimeout(pendingTimer);
      pendingTimer = null;
    }
    lastBroadcast = performance.now();
    server.publish(TOPIC, snapshot());
  }

  function broadcastThrottled(intervalMs: number) {
    if (pendingTimer) return; // one is already scheduled and will carry the latest state
    const wait = intervalMs - (performance.now() - lastBroadcast);
    if (wait <= 0) broadcastNow();
    else pendingTimer = setTimeout(broadcastNow, wait);
  }

  /** throttle: 0 = broadcast now, otherwise the minimum interval in ms. */
  function setState(next: RoomState, throttle: number) {
    if (next === state) return;
    noteLayout(state, next);
    // room.set to another size drops the mesh from the state (server/state.ts): forget its bytes and file too.
    if (state.mesh && !next.mesh) {
      try {
        mesh.clear();
        log("room mesh removed");
      } catch (e) {
        log(`removing the room mesh failed: ${e instanceof Error ? e.message : String(e)}`);
      }
    }
    state = next;
    if (state.browser === null) latestFrame = null;
    physics.sync(state);
    if (throttle > 0) broadcastThrottled(throttle);
    else broadcastNow();
  }

  // Fixed-step physics at 60 Hz, catching up on late timer ticks (at most a few steps).
  let physicsClock = performance.now();
  const physicsTimer = setInterval(() => {
    const now = performance.now();
    if (!physics.hasBodies()) {
      physicsClock = now;
      return;
    }
    let steps = 0;
    let awake = false;
    while (physicsClock + PHYSICS_DT * 1000 <= now && steps < 4) {
      awake = physics.step() || awake;
      physicsClock += PHYSICS_DT * 1000;
      steps += 1;
    }
    if (steps === 4) physicsClock = now;
    if (steps === 0) return;
    const slept = physics.justSlept(awake);
    if (!awake && !slept) return;
    // Cube poses, the tower (poses, phase, turn, status) and the cursor following the AI's block.
    const next = physics.readState(state);
    if (next === state) return;
    noteLayout(state, next);
    state = next;
    // The last snapshot after everything fell asleep goes out at once, so clients see the resting pose.
    if (slept) broadcastNow();
    else broadcastThrottled(PHYSICS_BROADCAST_MS);
  }, 1000 / 60);

  const server: Server<SocketData> = Bun.serve<SocketData>({
    port: opts.port ?? 4517,
    hostname: opts.hostname,
    routes: {
      "/": () =>
        new Response(
          `3D-AI state server\nWebSocket: ${WS_PATH}?role=console|headset\nHeadsets connected: ${headsets.length}\n${poseSourceLine()}Cubes: ${state.objects.length}\nChess: ${state.chess ? state.chess.status : "none"}\n${towerLine(state)}\n${treeLines(state).join("\n")}\n${propsLine(state)}\n${diceLines(state).join("\n")}\n${browserLine(state)}\n${decorLine(state, images.count)}\n${meshLine(state.mesh)}\nFollow: ${state.follow}${state.followHand ? ` (${state.followHand} hand)` : ""}\n`,
          { headers: { "content-type": "text/plain; charset=utf-8" } },
        ),
      [WS_PATH]: (req: Request, srv: Server<SocketData>) => {
        const role = new URL(req.url).searchParams.get("role");
        if (role !== "console" && role !== "headset") {
          return new Response("role must be console or headset", { status: 400 });
        }
        if (srv.upgrade(req, { data: { role, id: nextId++ } })) return undefined;
        return new Response("WebSocket upgrade failed", { status: 400 });
      },
      "/health": () => Response.json({ ok: true }),
      "/images": { GET: () => handleList(images), POST: (req: Request) => handleUpload(images, req, log) },
      "/images/:id": { GET: (req: BunRequest<"/images/:id">) => images.response(req.params.id) },
      "/mesh": {
        GET: (req: Request) => mesh.response(req),
        POST: (req: Request) => handleMeshUpload(mesh, req, state.room, (info) => setState({ ...state, mesh: info }, 0), log),
        DELETE: () => {
          if (!state.mesh) return new Response("No room mesh", { status: 404, headers: { "content-type": "text/plain; charset=utf-8" } });
          setState({ ...state, mesh: null }, 0);
          return new Response("Room mesh removed", { headers: { "content-type": "text/plain; charset=utf-8" } });
        },
      },
    },
    fetch() {
      return new Response("Not found", { status: 404 });
    },
    websocket: {
      open(ws: ServerWebSocket<SocketData>) {
        ws.subscribe(TOPIC);
        if (ws.data.role === "headset") {
          ws.subscribe(INPUT_TOPIC);
          headsets.push(ws.data.id);
          setState(setHeadsetCount(state, headsets.length), 0);
        } else {
          ws.subscribe(FRAME_TOPIC);
          consoles += 1;
          setState(setConsoleCount(state, consoles), 0);
        }
        log(`ws open role=${ws.data.role}`);
        ws.send(snapshot());
        if (ws.data.role === "console" && latestFrame) ws.send(latestFrame);
      },
      message(ws: ServerWebSocket<SocketData>, raw) {
        if (typeof raw !== "string") {
          // A binary frame: the headset's browser picture, relayed to consoles while the browser is open.
          if (ws.data.role !== "headset" || state.browser === null) return;
          const bytes = new Uint8Array(raw.buffer, raw.byteOffset, raw.byteLength);
          if (!decodeFrame(bytes)) return;
          latestFrame = bytes.slice();
          server.publish(FRAME_TOPIC, latestFrame);
          return;
        }
        const input = parseBrowserInput(raw);
        if (input) {
          // Input for the page in the headset: relayed, never applied to the state, stored or logged.
          if (ws.data.role !== "console") return;
          const refusal = state.browser === null ? { reason: "No browser", code: "no_browser" as const } : headsets.length === 0 ? { reason: "Headset not connected" } : null;
          if (refusal) {
            ws.send(JSON.stringify({ type: "error", ...refusal } satisfies ServerMessage));
            return;
          }
          server.publish(INPUT_TOPIC, JSON.stringify(input));
          return;
        }
        const msg = parseClientMessage(raw);
        if (!msg) return; // malformed: ignore
        // Only a headset may report the headset pose.
        if (msg.type === "headset.pose" && ws.data.role !== "headset") return;
        // With several headsets open only the pose source's poses count (see poseSource.ts).
        if (msg.type === "headset.pose" && !poseSource.accept(ws.data.id, poseHasHands(msg), now())) return;
        const result = applyMessage(state, msg, ws.data.role, makeId, images.lookup);
        if (result.error) {
          const err: ServerMessage = { type: "error", reason: result.error };
          if (result.code) err.code = result.code;
          ws.send(JSON.stringify(err));
        }
        if (msg.type === "tower.grab" && !result.error) towerHolder = ws.data.id;
        // Browser changes go to the log (addresses and titles only; input and pictures never do).
        if (msg.type.startsWith("browser.") && result.state !== state) {
          const b = result.state.browser;
          log(`${msg.type} from ${ws.data.role}: ${b ? `seq ${b.seq} ${b.url}${msg.type === "browser.location" ? ` "${b.title}"` : ""}` : "closed"}`);
        }
        // Follow mode: a new pose (or a change of mode) may move the cursor.
        const followed = stepFollow(followFilter, result.state, now(), msg.type === "headset.pose");
        followFilter = followed.filter;
        setState(followed.state, msg.type === "headset.pose" ? POSE_BROADCAST_MS : 0);
        if (msg.type === "bubble.set") restartBubbleTimer();
        // The held block's hand motion and release go to the simulation (phase "held" only).
        if (ws.data.role === "headset" && msg.type === "tower.drag") physics.tower.drag({ x: msg.dx, y: msg.dy, z: msg.dz });
        if (ws.data.role === "headset" && msg.type === "tower.release") physics.tower.release();
        // prop.toss was checked by the reducer; the simulation throws it.
        if (msg.type === "prop.toss" && !result.error && state.headset.head) physics.props.toss(msg.id, state.headset.head);
      },
      close(ws: ServerWebSocket<SocketData>) {
        if (ws.data.role === "headset") {
          // A headset that goes away while holding a block lets go of it.
          if (towerHolder === ws.data.id) {
            towerHolder = null;
            if (physics.tower.isHolding()) physics.tower.release();
          }
          const i = headsets.indexOf(ws.data.id);
          if (i >= 0) headsets.splice(i, 1);
          const wasSource = poseSource.remove(ws.data.id);
          let next = setHeadsetCount(state, headsets.length);
          if (wasSource && headsets.length > 0) next = clearHeadsetPose(next);
          if (headsets.length === 0) latestFrame = null;
          setState(next, 0);
        } else {
          consoles = Math.max(0, consoles - 1);
          setState(setConsoleCount(state, consoles), 0);
        }
        log(`ws close role=${ws.data.role}`);
      },
    },
  });

  return {
    server,
    getState: () => state,
    stopLoops() {
      if (pendingTimer) clearTimeout(pendingTimer);
      pendingTimer = null;
      if (bubbleTimer) clearTimeout(bubbleTimer);
      clearInterval(physicsTimer);
      writeLayout(); // flush a pending write (hot reload starts a new app)
      writeScene(true);
    },
    async stop() {
      writeLayout();
      writeScene(true);
      if (pendingTimer) clearTimeout(pendingTimer);
      if (bubbleTimer) clearTimeout(bubbleTimer);
      clearInterval(physicsTimer);
      await server.stop(true);
      physics.free();
    },
  };
}
