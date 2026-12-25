// Entry point: `bun run dev` (hot reload) or `bun run start`.
// The server holds the room state and speaks WebSocket at /ws; the Mac app
// (macos/) and the Vision Pro app (visionos/) are its clients.
import { join } from "node:path";
import { DEFAULT_PORT } from "../shared/protocol";
import { startApp, type App } from "./app";

const port = Number(process.env.PORT ?? DEFAULT_PORT);
// Room size, layers and landmarks are saved here (repo-root data/, not cwd: the Mac app starts bun elsewhere).
const layoutFile = process.env.ROOM_LAYOUT_FILE || join(import.meta.dir, "..", "data", "room-layout.json");
// Pictures uploaded for the frames (POST /images).
const imagesDir = process.env.IMAGES_DIR || join(import.meta.dir, "..", "data", "images");
// The room mesh from the headset's scan (POST /mesh).
const meshFile = process.env.ROOM_MESH_FILE || join(import.meta.dir, "..", "data", "room-mesh.bin");
// Cubes, trees, balls, balloons, dice, the chess game and the tower (written when things come to rest).
const sceneFile = process.env.ROOM_SCENE_FILE || join(import.meta.dir, "..", "data", "room-scene.json");

// Under `bun --hot` this file re-runs on every edit; stop the previous app's timers
// so its physics loop does not keep broadcasting stale state.
const g = globalThis as { __roomApp?: App; __roomSignals?: boolean };
g.__roomApp?.stopLoops();

const app = startApp({
  port,
  layoutFile,
  imagesDir,
  meshFile,
  sceneFile,
  log: (line) => console.log(line),
});

g.__roomApp = app;

// The Mac app stops its bun with SIGTERM: write a pending layout or scene change before exiting.
if (!g.__roomSignals) {
  g.__roomSignals = true;
  for (const sig of ["SIGTERM", "SIGINT"] as const) {
    process.on(sig, () => {
      g.__roomApp?.stopLoops();
      process.exit(0);
    });
  }
}

console.log(`3D-AI state server on ${app.server.url}`);
console.log(`  WebSocket  ${app.server.url}ws?role=console|headset`);
console.log(`  Layout     ${layoutFile}`);
console.log(`  Pictures   ${imagesDir}`);
console.log(`  Room mesh  ${meshFile}`);
console.log(`  Scene      ${sceneFile}`);
