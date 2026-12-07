import { describe, expect, it } from "vitest";
import { keyCommand } from "./commands";

const press = (key: string, mods: { shift?: boolean; alt?: boolean; ctrl?: boolean } = {}) =>
  keyCommand({ key, ctrlKey: mods.ctrl ?? true, shiftKey: mods.shift ?? false, altKey: mods.alt ?? false });

describe("keys without a menu bar", () => {
  it("match the Mac menu with Ctrl for Command", () => {
    expect(press("k")).toBe("palette");
    expect(press("1")).toBe("go:mission");
    expect(press("9")).toBe("go:agents");
    expect(press("N", { shift: true })).toBe("newBranch");
    expect(press("ArrowLeft", { alt: true })).toBe("previousView");
    expect(press("c")).toBeNull();
    expect(press("k", { ctrl: false })).toBeNull();
  });
});
