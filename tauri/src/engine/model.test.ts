import { describe, expect, it } from "vitest";
import { addStage, approve, canRemoveStage, isDone, needs, newEngine, start, stateOf, stop } from "./model";
import { sampleEngine } from "./sample";

const care = sampleEngine();
const item = (engine: typeof care, id: string) => engine.items.find((i) => i.id === id)!;

describe("engines", () => {
  it("lists what waits for a person, but not from an engine that is off", () => {
    expect(needs([care]).map((n) => n.item.id)).toEqual(["webhook"]);
    expect(needs([{ ...care, on: false }])).toEqual([]);
    expect(stateOf(care.items)).toBe("ask");
  });

  it("finishes a stage or carries on, depending on the question", () => {
    const merged = approve(care, "webhook");
    expect(isDone(merged, item(merged, "webhook"))).toBe(true);
    const asking = { ...care, items: [{ ...item(care, "webhook"), stage: 1, ask: { ...item(care, "webhook").ask!, then: "continue" as const } }] };
    expect(approve(asking, "webhook").items[0]).toMatchObject({ stage: 1, state: "run" });
    expect(approve(care, "csv")).toEqual(care);
  });

  it("starts a waiting signal once", () => {
    const started = start(care, "dark");
    expect(started.items[0]).toMatchObject({ id: "dark", stage: 0 });
    expect(start(started, "dark")).toBe(started);
  });

  it("keeps what was stopped, with the stage it reached", () => {
    expect(stop(care, "tokyo").stopped[0]).toMatchObject({ stage: "Verify", cents: 225 });
    expect(stop(care, "remind")).toBe(care);
  });

  it("adds a stage without reopening finished work, and refuses a repeat", () => {
    const longer = addStage(care, { name: "Announce", by: "agent", check: "Changelog updated" });
    expect(longer.stages).toHaveLength(5);
    expect(isDone(longer, item(longer, "remind"))).toBe(true);
    expect(addStage(longer, { name: "announce", by: "agent", check: "x" })).toBe(longer);
  });

  it("removes stages only from an empty engine", () => {
    expect(canRemoveStage(care)).toBe(false);
    expect(canRemoveStage(newEngine("blank", "/b", "b"))).toBe(true);
  });
});
