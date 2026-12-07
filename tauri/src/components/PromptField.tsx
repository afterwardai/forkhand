import type { KeyboardEvent, Ref } from "react";
import { TextArea } from "./primitives";

/** A prompt box that grows with its text. Return sends; Shift-Return starts a new line. */
export function PromptField({ value, onChange, onSubmit, onKeyDown, disabled, placeholder, minLines = 3, maxLines = 10, autoFocus, ref }: {
  value: string;
  onChange: (v: string) => void;
  onSubmit?: () => void;
  /** Sees each key first; `preventDefault()` keeps Return from sending. */
  onKeyDown?: (e: KeyboardEvent<HTMLTextAreaElement>) => void;
  disabled?: boolean;
  placeholder: string;
  minLines?: number;
  maxLines?: number;
  autoFocus?: boolean;
  ref?: Ref<HTMLTextAreaElement>;
}) {
  // Newlines plus a rough count of wrapped lines; only the start is looked at, so a huge paste costs nothing.
  const sample = value.slice(0, 20_000);
  const lines = Math.min(maxLines, Math.max(minLines, sample.split("\n").length + Math.floor(sample.length / 90)));
  return (
    <TextArea
      ref={ref}
      rows={lines}
      autoFocus={autoFocus}
      disabled={disabled}
      value={value}
      placeholder={placeholder}
      aria-label={placeholder}
      style={{ resize: "none" }}
      onChange={(e) => onChange(e.target.value)}
      onKeyDown={(e) => {
        onKeyDown?.(e);
        if (e.defaultPrevented) return;
        if (e.key !== "Enter" || e.shiftKey || e.nativeEvent.isComposing || !onSubmit) return;
        e.preventDefault();
        onSubmit();
      }}
    />
  );
}
