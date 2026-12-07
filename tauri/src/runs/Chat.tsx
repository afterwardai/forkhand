// Conversations with an agent: the messages, what it is doing while you wait, and the box to write the next one.

import { useContext, useEffect, useRef, useState, type KeyboardEvent } from "react";
import { Button, Icon, IconButton, Markdown, ModelLabel, PromptField, SegmentedTabs, Spinner } from "../components";
import * as api from "../lib/api";
import { ago } from "../lib/format";
import { useAsync, useChat, useNow, usePr } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import type { ChatMessage, ChatSubject, JobEvent, JobRun, LiveReply, PullRequest } from "../lib/types";
import { closeView, copy, getUi, openPr, openRun, run as attempt, setUi } from "../lib/ui";
import { AgentPicker } from "./AgentPicker";
import { agoWords, cost, isHtmlOf, labelOf, ShowRun, timeOf, useFlash, writesOf } from "./common";
import { insertMention, matchingCommands, mentionFiles, providerReady } from "./logic";

/** Puts words back into the box of the chat with this key. */
const editors = new Map<string, (text: string) => void>();

/** What a run's result says, as text an agent can be given. */
const resultText = async (run: JobRun) => (isHtmlOf(run) ? await api.plainText(run.output ?? "", 12_000) : (run.output ?? ""));
const runSubject = (run: JobRun) => async (): Promise<ChatSubject> => ({ result: { title: labelOf(run), output: await resultText(run) } });

// ---- what the agent thought and did

function Step({ icon, children }: { icon: string; children: React.ReactNode }) {
  return (
    <div className="row" style={{ alignItems: "baseline", gap: 7 }}>
      <Icon name={icon} size={10} className="faint" />
      <div className="fill">{children}</div>
    </div>
  );
}

const toolIcons: Record<string, string> = { Read: "doc.text", Grep: "magnifyingglass", Glob: "folder", Bash: "chevron.left.forwardslash.chevron.right" };

function Said({ text }: { text: string }) {
  const { data } = useAsync(async () => (text.includes("{") ? api.readableText(text) : text), [text]);
  return <div className="dim runs-clamp3">{data ?? text}</div>;
}

function StepList({ steps }: { steps: JobEvent[] }) {
  return (
    <div className="runs-steps">
      {steps.map((e) => {
        if (e.kind === "thought") return <Step key={e.id} icon="brain"><div className="dim runs-clamp6" style={{ fontStyle: "italic" }}>{e.text}</div></Step>;
        if (e.kind === "said") return <Step key={e.id} icon="sparkle"><Said text={e.text} /></Step>;
        if (e.kind === "tool") {
          return (
            <Step key={e.id} icon={toolIcons[e.title] ?? "hammer"}>
              <div className="truncate dim"><b>{e.title} </b><span className="mono">{e.text}</span></div>
            </Step>
          );
        }
        if (e.kind === "toolResult" && e.isError) {
          return <Step key={e.id} icon="exclamationmark.triangle"><div className="truncate mono bad">{e.text.split("\n")[0] || "It failed."}</div></Step>;
        }
        return null;
      })}
    </div>
  );
}

/** A reply as it is being written. */
function LiveReplyView({ live }: { live: LiveReply }) {
  return (
    <div className="col">
      {live.steps.length > 0 && <StepList steps={live.steps} />}
      {live.thinking && (
        <Step icon="brain">
          {/* The end of the thought is what is new, so that is what is kept in view. */}
          <div className="caption dim runs-pre" style={{ fontStyle: "italic" }}>{live.thinking.length > 600 ? `…${live.thinking.slice(-600)}` : live.thinking}</div>
        </Step>
      )}
      {live.text && <Markdown text={live.text} />}
    </div>
  );
}

// ---- the messages

export function ChatMessages({ chatKey, subject, pr, run }: { chatKey: string; subject?: () => Promise<ChatSubject>; pr?: PullRequest; run?: JobRun }) {
  const chat = useChat(chatKey);
  const [openSteps, setOpenSteps] = useState<string[]>([]);
  const [copied, flash] = useFlash();
  const now = useNow();
  if (!chat) return null;
  const messages = chat.thread.messages;
  const busy = chat.busy;

  const about = async (): Promise<ChatSubject> => (run ? runSubject(run)() : subject ? subject() : "pullRequest");
  const who = chat.agent ?? run?.agent ?? null;
  const send = async (question: string) => attempt(api.sendChat(chatKey, await about(), pr?.number ?? null, question, who));
  /** Asks the question again in place of a reply. */
  const retry = async (question: string, reply: ChatMessage) => attempt(api.retryChat(chatKey, reply.id, await about(), pr?.number ?? null, question, who));
  const questionBefore = (i: number) => messages.slice(0, i).reverse().find((m) => m.role === "user")?.text;
  const copyIt = (m: ChatMessage) => {
    void copy(m.text);
    flash(m.id);
  };

  const bubble = (m: ChatMessage, i: number) => {
    if (m.role === "user") {
      return (
        <div key={m.id} className="col" style={{ alignItems: "flex-end", gap: 4 }}>
          <div className="runs-bubble runs-pre">{m.text}</div>
          <div className="row" style={{ gap: 4 }}>
            <span className="caption faint">{agoWords(ago(m.at, now))}</span>
            <IconButton icon="arrow.clockwise" size={11} help="Ask this again" disabled={!!busy} onClick={() => void send(m.text)} />
            <IconButton icon="pencil" size={11} help="Edit: put it back in the box, and take it and what followed out of the thread" disabled={!!busy}
              onClick={() => { editors.get(chatKey)?.(m.text); void attempt(api.editChat(chatKey, m.id)); }} />
            <IconButton icon={copied === m.id ? "checkmark" : "doc.on.doc"} size={11} help="Copy" onClick={() => copyIt(m)} />
            <IconButton icon="trash" size={11} help="Remove this message and its reply" disabled={!!busy} onClick={() => void attempt(api.removeChatMessage(chatKey, m.id))} />
          </div>
        </div>
      );
    }
    const question = questionBefore(i);
    if (m.isError) {
      return (
        <div key={m.id} className="row" style={{ alignItems: "flex-start" }}>
          <Icon name="exclamationmark.triangle.fill" size={12} className="warn" />
          <div className="col" style={{ gap: 6, alignItems: "flex-start" }}>
            <div className="runs-pre">{m.text}</div>
            {question && <Button variant="outline" size="xs" disabled={!!busy} onClick={() => void retry(question, m)}>Try again</Button>}
          </div>
        </div>
      );
    }
    const steps = m.steps ?? [];
    const tools = steps.filter((s) => s.kind === "tool").length;
    const thought = steps.some((s) => s.kind === "thought");
    const shown = openSteps.includes(m.id);
    return (
      <div key={m.id} className="col" style={{ gap: 6 }}>
        <div className="row wrap" style={{ gap: 6 }}>
          <span className="dot agent" />
          <span className="micro dim">Agent</span>
          {m.model && <span className="faint"><ModelLabel model={m.model} size={12} /></span>}
          {m.costUSD != null && <span className="mono nums faint">{cost(m.costUSD)}</span>}
          <span className="mono faint">{timeOf(m.at)}</span>
        </div>
        {steps.length > 0 && (
          <>
            <button
              type="button"
              className="row caption dim"
              style={{ gap: 5 }}
              aria-expanded={shown}
              title="Show what the agent thought and did before answering"
              onClick={() => setOpenSteps(shown ? openSteps.filter((x) => x !== m.id) : [...openSteps, m.id])}
            >
              <Icon name={shown ? "chevron.down" : "chevron.right"} size={8} />
              {(thought ? "Thought" : "Worked") + (tools > 0 ? `${thought ? " and made " : ": "}${tools} tool call${tools === 1 ? "" : "s"}` : thought ? "" : " it out")}
            </button>
            {shown && <StepList steps={steps} />}
          </>
        )}
        <div className="runs-select"><Markdown text={m.text} /></div>
        <div className="row wrap" style={{ gap: 12 }}>
          <button type="button" className="row caption dim" style={{ gap: 5 }} onClick={() => copyIt(m)}>
            <Icon name={copied === m.id ? "checkmark" : "doc.on.doc"} size={11} />{copied === m.id ? "Copied" : "Copy"}
          </button>
          {question && (
            <button type="button" className="row caption dim" style={{ gap: 5 }} disabled={!!busy} title="Ask the same question again" onClick={() => void retry(question, m)}>
              <Icon name="arrow.clockwise" size={11} />Answer again
            </button>
          )}
          {/* Only a text result can be swapped for a reply; a visual report is rebuilt by running the job again. */}
          {run && !isHtmlOf(run) && (
            <button type="button" className="row caption dim" style={{ gap: 5 }} title="Replace this job's result with this reply" onClick={() => void attempt(api.useAsResult(run.id, m.text))}>
              <Icon name="arrow.triangle.2.circlepath" size={11} />Use as the result
            </button>
          )}
        </div>
      </div>
    );
  };

  return (
    <div className="col" style={{ gap: 12 }}>
      {messages.map(bubble)}
      {busy && chat.live && <LiveReplyView live={chat.live} />}
      {busy && (
        <div className="row">
          <span className="agent"><Spinner /></span>
          <span className="mono agent truncate fill">{busy}</span>
          <Button variant="outline" size="xs" title="Stop this reply (Esc)" onClick={() => void attempt(api.stopChat(chatKey))}>Stop</Button>
        </div>
      )}
    </div>
  );
}

// ---- the box

interface Command { id: string; help: string; run: () => void }

interface ComposerProps {
  chatKey: string;
  pr?: PullRequest;
  placeholder: string;
  suggestions: string[];
  /** Set under a run: the run whose result a reply can replace, and which /stop stops. */
  run?: JobRun;
  subject: () => Promise<ChatSubject>;
  /** Has the agent act on what is written, as a new attempt. */
  act?: (note: string) => void;
  /** Show the messages above the box. Under a run they are in the run's thread. */
  transcript?: boolean;
}

function Composer({ chatKey, pr, placeholder, suggestions, run, subject, act, transcript }: ComposerProps) {
  const chat = useChat(chatKey);
  const settings = useSlice("settings");
  const detail = usePr(pr?.number ?? null);
  const [draft, setDraft] = useState("");
  const [shown, setShown] = useState(true);
  const [acting, setActing] = useState(false);
  const field = useRef<HTMLTextAreaElement>(null);
  const end = useRef<HTMLDivElement>(null);

  const messages = chat?.thread.messages ?? [];
  const busy = chat?.busy ?? null;
  const running = run?.status === "running";
  const agent = chat?.agent ?? run?.agent ?? settings.defaultAgent;
  const ready = providerReady(agent, settings);
  const spent = messages.reduce((a, m) => a + (m.costUSD ?? 0), 0);

  useEffect(() => {
    editors.set(chatKey, (text) => {
      setDraft(text);
      field.current?.focus();
    });
    return () => void editors.delete(chatKey);
  }, [chatKey]);

  // Without the changed files, "@" has nothing to offer.
  useEffect(() => {
    if (pr && draft.includes("@") && !detail?.detail && !detail?.loading) void api.loadPrDetail(pr.number).catch(() => {});
  }, [pr?.number, draft.includes("@"), !!detail?.detail]);

  useEffect(() => {
    if (transcript && shown) end.current?.scrollIntoView({ block: "nearest" });
  }, [messages.length, busy === null, shown]);

  const send = async (text: string) => {
    const q = text.trim();
    if (!q || busy) return;
    setDraft("");
    setShown(true);
    await attempt(api.sendChat(chatKey, await subject(), pr?.number ?? null, q, agent));
  };

  const commands: Command[] = [];
  const say = (id: string, help: string, run: () => void) => commands.push({ id, help, run: () => { setDraft(""); run(); } });
  if (act) {
    say("/act", "The agent does what you write next, in the run's worktree", () => setActing(true));
    say("/ask", "The agent only answers; it changes nothing", () => setActing(false));
    say("/retry", "Run this job again as it is", () => act(""));
  }
  if (run && running) say("/stop", "Stop the run", () => void attempt(api.stopRun(run.id)));
  if (busy) say("/stop", "Stop this reply", () => void attempt(api.stopChat(chatKey)));
  say("/copy", "Copy the agent's last reply", () => {
    const last = [...messages].reverse().find((m) => m.role === "assistant" && !m.isError);
    if (last) void copy(last.text);
  });
  say("/clear", "Delete this conversation", () => void attempt(api.clearChat(chatKey)));
  if (pr) say("/pr", "Open the pull request", () => openPr(pr.number));

  const matching = matchingCommands(draft, commands);
  const files = pr ? mentionFiles(draft, detail?.detail?.files.map((f) => f.path) ?? []) : [];

  const submit = () => {
    if (matching[0]) return matching[0].run();
    if (acting && act) {
      const note = draft.trim();
      if (!note || busy || running || !ready) return;
      // What you asked goes in the thread, so the conversation shows why the next attempt started.
      void attempt(api.noteChat(chatKey, note)).then(() => act(note));
      setDraft("");
      return;
    }
    if (ready) void send(draft);
  };

  const keys = (e: KeyboardEvent<HTMLTextAreaElement>) => {
    if (e.key === "ArrowUp" && !draft) {
      // Up in an empty box brings back what you last wrote.
      const last = [...messages].reverse().find((m) => m.role === "user");
      if (last) {
        e.preventDefault();
        setDraft(last.text);
      }
    } else if (e.key === "Tab" && (files[0] || matching[0])) {
      e.preventDefault();
      setDraft(files[0] ? insertMention(draft, files[0]) : matching[0]!.id);
    } else if (e.key === "Escape" && (busy || draft || running)) {
      e.preventDefault();
      e.stopPropagation();
      e.nativeEvent.stopPropagation();
      if (busy) void attempt(api.stopChat(chatKey));
      else if (draft) setDraft("");
      else if (run) void attempt(api.stopRun(run.id));
    }
  };

  const talking = messages.length > 0 || !!busy;
  return (
    <div className="runs-band" style={{ background: "var(--card)", borderBottom: 0, borderTop: "1px solid var(--border)" }}>
      {transcript && talking && (
        <>
          {shown && (
            <div className="scroll" style={{ maxHeight: 340, padding: 12 }}>
              <ChatMessages chatKey={chatKey} subject={subject} pr={pr} />
              <div ref={end} />
            </div>
          )}
          <button type="button" className="row caption dim" style={{ padding: "0 14px", height: 23, gap: 5 }} onClick={() => setShown(!shown)}>
            <Icon name={shown ? "chevron.down" : "chevron.up"} size={10} />
            {shown ? "Hide conversation" : `Show conversation · ${messages.length}`}
          </button>
        </>
      )}
      {!talking && !draft && chat && (
        <div className="row" style={{ padding: "10px 12px 0", gap: 6, overflowX: "auto" }}>
          {suggestions.map((s) => <button key={s} type="button" className="runs-suggest" disabled={!ready} onClick={() => void send(s)}>{s}</button>)}
        </div>
      )}
      {(matching.length > 0 || files.length > 0) && (
        <div className="runs-helper">
          {matching.map((c) => (
            <button key={c.id + c.help} type="button" onClick={c.run}>
              <span className="mono info" style={{ width: 64 }}>{c.id}</span>
              <span className="caption dim truncate">{c.help}</span>
            </button>
          ))}
          {files.map((f) => (
            <button key={f} type="button" onClick={() => setDraft(insertMention(draft, f))}>
              <Icon name="doc" size={10} className="faint" />
              <span className="mono truncate" style={{ direction: "rtl" }}><bdi>{f}</bdi></span>
            </button>
          ))}
        </div>
      )}
      <div className="runs-composer">
        <div style={{ padding: "6px 10px" }}>
          <PromptField
            ref={field}
            value={draft}
            onChange={setDraft}
            onKeyDown={keys}
            // While a reply is being written, only a command can be typed.
            disabled={!!busy && !draft.startsWith("/")}
            onSubmit={submit}
            placeholder={acting ? "Tell the agent what to do next…" : placeholder}
            minLines={1}
            maxLines={8}
          />
        </div>
        <div className="hline muted" />
        <div className="row" style={{ padding: "5px 10px", gap: 10 }}>
          {act && (
            <span title={acting ? "The agent does what you write, in a worktree, as a new attempt." : "The agent answers and changes nothing."}>
              <SegmentedTabs items={[{ value: "ask", title: "Ask" }, { value: "act", title: "Act" }]} value={acting ? "act" : "ask"} onChange={(v) => setActing(v === "act")} />
            </span>
          )}
          <AgentPicker selection={agent} onChange={(next) => void attempt(api.setChatAgent(chatKey, next))} />
          {spent > 0 && <span className="mono nums faint" title="Spent in this chat">{cost(spent)}</span>}
          <span className="spacer" />
          <span className="caption faint nowrap" style={{ overflow: "hidden", textOverflow: "ellipsis", minWidth: 0 }}>/ commands   @ files</span>
          {busy || running ? (
            <Button variant="destructive" size="xs" icon="stop.fill" title={busy ? "Stop this reply (Esc)" : "Stop the run"} onClick={() => void attempt(busy ? api.stopChat(chatKey) : api.stopRun(run!.id))}>Stop</Button>
          ) : (
            <Button
              variant={acting ? "agent" : "default"}
              size="xs"
              icon={acting ? "hammer" : "arrow.up"}
              disabled={!draft.trim() || !ready}
              title={ready ? (acting ? "Have the agent do this (Return)" : "Send (Return). Shift-Return adds a line.") : "Add an API key in Settings first"}
              onClick={submit}
            >
              {acting ? "Do it" : "Send"}
            </Button>
          )}
        </div>
      </div>
    </div>
  );
}

/** "Ask about this PR". */
export function PullRequestChat({ pr }: { pr: PullRequest }) {
  return (
    <Composer
      key={pr.number}
      chatKey={`pr:${pr.number}`}
      pr={pr}
      subject={async () => "pullRequest"}
      placeholder={`Ask an agent about #${pr.number}…`}
      suggestions={catalog().chatSuggestions.pr}
      transcript
    />
  );
}

/** The box of a run's thread: ask about the result, or have the agent act on what you write. */
export function RunChat({ run }: { run: JobRun }) {
  const show = useContext(ShowRun);
  const pr = useSlice("prs").pullRequests.find((p) => p.number === run.prNumber);
  const key = `run:${run.id}`;
  const chat = useChat(key);

  // A run that only reads cannot make changes however it is asked, so acting on it starts a chat in its own worktree on the pull
  // request's branch, given the run's findings and what you asked.
  const act = async (note: string) => {
    const override = chat?.agent ?? null;
    let id: string | null | undefined;
    if (!writesOf(run) && pr) {
      const findings = await resultText(run);
      const task = `${note}\n\nThis is the result of "${labelOf(run)}" to work from. Make the changes it calls for:\n${findings.slice(0, 12_000)}`;
      id = await attempt(api.startChat(task, pr.number, true, override));
    } else {
      id = await attempt(api.rerun(run.id, note || null, null, override));
    }
    if (!id) return;
    if (override) await attempt(api.setChatAgent(`run:${id}`, override));
    setUi({ selectedJobId: id });
    // The next attempt opens where this one is shown, so the conversation carries on in front of you.
    if (show) show(id);
    else if (getUi().activeView) {
      openRun(id);
      if (run.status === "failed") closeView(`run:${run.id}`);
    }
  };

  return (
    <Composer
      key={run.id}
      chatKey={key}
      pr={pr}
      run={run}
      subject={runSubject(run)}
      placeholder="Ask about this run…"
      suggestions={catalog().chatSuggestions.result}
      act={run.external ? undefined : (note) => void act(note)}
    />
  );
}
