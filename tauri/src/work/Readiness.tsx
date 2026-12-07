// How well this repository lets an agent work without a person, read from its files. `ReadinessView.swift`.

import { useEffect } from "react";
import * as api from "../lib/api";
import { fromReference } from "../lib/format";
import { useSlice } from "../lib/store";
import type { ReadinessReport } from "../lib/types";
import { go, run } from "../lib/ui";
import { Box, Button, KpiTile, Spinner, ThinBar } from "../components";
import { providerReady, dayMonth } from "./util";
import "./work.css";

const grid = { display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(168px, 1fr))", gap: 12 };

export function Readiness() {
  const factory = useSlice("factory");
  const repo = useSlice("repo").repo;
  const report = factory.readiness;
  useEffect(() => {
    if (repo && !report) void run(api.scanReadiness());
  }, [repo?.path]);
  return (
    <div className="work-scroll">
      <div className="work-column" style={{ padding: 20 }}>
        <div className="row" style={{ gap: 10 }}>
          <h1 className="title">Readiness</h1>
          <span className="dim truncate">How well this repository lets an agent work without a person</span>
          <span className="spacer" />
          {factory.readinessScanning && <Spinner />}
          <Button disabled={factory.readinessScanning} onClick={() => void run(api.scanReadiness())}>Rescan</Button>
        </div>
        {report ? <Report report={report} /> : (
          <p className="dim" style={{ paddingTop: 20 }}>{factory.readinessScanning ? "Reading the repository…" : "Press Rescan to score this repository."}</p>
        )}
      </div>
    </div>
  );
}

function Report({ report }: { report: ReadinessReport }) {
  const history = useSlice("factory").readinessHistory;
  const repo = useSlice("repo").repo;
  const ready = providerReady(useSlice("settings"));
  const level = report.level;
  const progress = report.progress;
  const done = report.categories.reduce((n, c) => n + c.passed, 0);
  const total = report.categories.reduce((n, c) => n + c.checks.length, 0);
  const steps = report.nextSteps;
  return (
    <>
      <div style={grid}>
        <KpiTile label="Level" value={`${level} of 5`} detail="agent readiness" icon="gauge.with.needle" />
        <KpiTile label="Checks passed" value={done} detail={`of ${total}`} icon="checkmark.circle" />
        <KpiTile label="Progress" value={`${Math.round(progress * 100)}%`} detail="of all checks" icon="chart.line.uptrend.xyaxis"><ThinBar share={progress} /></KpiTile>
      </div>
      <div style={{ display: "flex", flexWrap: "wrap", gap: 16, alignItems: "flex-start" }}>
        <Box title="Category breakdown" icon="list.bullet.rectangle" style={{ flex: "1 1 420px", maxWidth: 560 }} trailing={<span className="caption faint truncate">{repo?.displayName} · level {level}</span>}>
          <div style={{ padding: "4px 0" }}>
            {report.categories.map((c) => {
              const l = c.level;
              return (
                <div key={c.title} className="row" style={{ gap: 12, padding: "6px 16px" }} title={c.checks.map((x) => `${x.passed ? "✓" : "✗"} ${x.title}`).join("\n")}>
                  <span style={{ width: 190, flex: "none" }}>{c.title}</span>
                  <span className="row fill" style={{ gap: 3 }}>
                    {[0, 1, 2, 3, 4].map((i) => <span key={i} style={{ flex: 1, height: 6, borderRadius: 2, background: i < l ? (l <= 2 ? "var(--warning)" : "var(--accent)") : "var(--secondary)" }} />)}
                  </span>
                  <span className={`caption nowrap ${l <= 2 ? "warn" : "faint"}`} style={{ width: 58, textAlign: "right" }}>Level {l}</span>
                </div>
              );
            })}
          </div>
        </Box>
        <div className="col" style={{ flex: "1 1 360px", gap: 16 }}>
          <Box title="Level over time" icon="chart.xyaxis.line" trailing={<span className="caption faint">each scan</span>}>
            <div style={{ padding: 13 }}><LevelChart points={history} /></div>
          </Box>
          <Box title={`To reach level ${Math.min(5, level + 1)}`} icon="flag">
            {steps.length === 0 && <p className="caption faint" style={{ padding: 13 }}>Every check passes.</p>}
            {steps.map((s) => (
              <div key={s.category + s.check} className="row" style={{ gap: 10, padding: "6px 16px" }}>
                <span className="dot warn" style={{ width: 7, height: 7 }} />
                <span className="fill">
                  <span className="truncate" style={{ display: "block" }}>{s.check}</span>
                  <span className="micro faint">{s.category}</span>
                </span>
                <Button
                  disabled={!ready}
                  onClick={() => {
                    void run(api.runJob({ kind: "implement", task: `Make this repository more ready for agents: ${s.check.toLowerCase()} (${s.category.toLowerCase()}). Add only what is missing.` }));
                    go("jobs");
                  }}
                >
                  Create task
                </Button>
              </div>
            ))}
          </Box>
        </div>
      </div>
    </>
  );
}

function LevelChart({ points }: { points: { date: number; level: number }[] }) {
  const height = 150;
  const y = (level: number) => height * (1 - (level - 1) / 4) * 0.9 + 4;
  const x = (i: number) => (points.length <= 1 ? 50 : (i / (points.length - 1)) * 100);
  return (
    <div style={{ position: "relative", height, margin: "0 4px" }}>
      {[1, 2, 3, 4, 5].map((l) => (
        <div key={l}>
          <span style={{ position: "absolute", left: 0, right: 0, top: y(l), height: 1, background: "var(--border-muted)" }} />
          <span className="faint" style={{ position: "absolute", left: 2, top: y(l) - 15, fontSize: "calc(10px * var(--ts))" }}>{l}</span>
        </div>
      ))}
      <svg width="100%" height={height} viewBox={`0 0 100 ${height}`} preserveAspectRatio="none" style={{ position: "absolute", inset: 0, overflow: "visible" }} aria-hidden>
        <polyline points={points.map((p, i) => `${x(i)},${y(p.level)}`).join(" ")} fill="none" stroke="var(--accent)" strokeWidth={2.2} vectorEffect="non-scaling-stroke" />
      </svg>
      {points.map((p, i) => (
        <span key={p.date} title={`Level ${p.level}, ${dayMonth(fromReference(p.date))}`} style={{ position: "absolute", left: `calc(${x(i)}% - 3.5px)`, top: y(p.level) - 3.5, width: 7, height: 7, borderRadius: "50%", background: "var(--accent)" }} />
      ))}
      {points.length <= 1 && <span className="micro faint" style={{ position: "absolute", left: 0, right: 0, bottom: -2, textAlign: "center" }}>Rescan on another day to see a trend</span>}
    </div>
  );
}
