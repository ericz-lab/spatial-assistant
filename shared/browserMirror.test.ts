import { describe, expect, test } from "bun:test";
import { MAX_FRAME_BYTES, MAX_TYPE_LENGTH, decodeFrame, encodeFrame, parseBrowserInput } from "./browserMirror";

describe("frames", () => {
  const jpeg = new Uint8Array([0xff, 0xd8, 9, 9, 0xff, 0xd9]);

  test("round trip, and the exact bytes the headset sends", () => {
    const f = encodeFrame({ seq: 3, w: 1280, h: 720 }, jpeg);
    const json = '{"seq":3,"w":1280,"h":720}';
    expect([...f.subarray(0, 8)]).toEqual([0x52, 0x42, 0x46, 0x31, 0, 0, 0, json.length]);
    expect(new TextDecoder().decode(f.subarray(8, 8 + json.length))).toBe(json);
    const d = decodeFrame(f)!;
    expect(d.header).toEqual({ seq: 3, w: 1280, h: 720 });
    expect([...d.jpeg]).toEqual([...jpeg]);
  });

  test("malformed frames are null", () => {
    const good = encodeFrame({ seq: 1, w: 10, h: 10 }, jpeg);
    const bad = (mut: (b: Uint8Array) => void) => {
      const b = good.slice();
      mut(b);
      return decodeFrame(b);
    };
    expect(bad((b) => (b[0] = 0x41))).toBeNull(); // magic
    expect(bad((b) => (b[7] = 200))).toBeNull(); // header longer than the frame
    expect(bad((b) => (b[good.length - jpeg.length] = 0))).toBeNull(); // not a JPEG
    expect(decodeFrame(encodeFrame({ seq: 1, w: 0, h: 10 }, jpeg))).toBeNull();
    expect(decodeFrame(encodeFrame({ seq: 1.5, w: 10, h: 10 }, jpeg))).toBeNull();
    expect(decodeFrame(new Uint8Array(3))).toBeNull();
    const huge = new Uint8Array(MAX_FRAME_BYTES + 1);
    huge.set(good);
    expect(decodeFrame(huge)).toBeNull();
  });
});

describe("input", () => {
  test("parses, clamps, cuts and drops extra fields", () => {
    expect(parseBrowserInput('{"type":"browser.click","u":0,"v":1,"x":5}')).toEqual({ type: "browser.click", u: 0, v: 1 });
    expect(parseBrowserInput({ type: "browser.click", u: -0.1, v: 0.5 })).toBeNull();
    expect(parseBrowserInput({ type: "browser.wheel", u: 0.5, v: 0.5, dx: -9, dy: 0.9 })).toEqual({ type: "browser.wheel", u: 0.5, v: 0.5, dx: -5, dy: 0.9 });
    expect(parseBrowserInput({ type: "browser.wheel", u: 0.5, v: 0.5, dy: 1 })).toBeNull();
    expect(parseBrowserInput({ type: "browser.type", text: "" })).toBeNull();
    expect((parseBrowserInput({ type: "browser.type", text: "字".repeat(600) }) as { text: string }).text).toBe("字".repeat(MAX_TYPE_LENGTH));
    expect(parseBrowserInput({ type: "browser.key", key: "backspace" })).toEqual({ type: "browser.key", key: "backspace" });
    expect(parseBrowserInput({ type: "browser.key", key: "tab" })).toBeNull();
    expect(parseBrowserInput({ type: "browser.history", action: "forward" })).toEqual({ type: "browser.history", action: "forward" });
    expect(parseBrowserInput({ type: "browser.history", action: "home" })).toBeNull();
    expect(parseBrowserInput({ type: "browser.navigate", url: "https://a.b/" })).toBeNull();
    expect(parseBrowserInput("not json")).toBeNull();
  });
});
