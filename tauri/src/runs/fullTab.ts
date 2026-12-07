// The tab last looked at on a run, so "View in full" opens on the same one.

let tab: string | null = null;
export const fullTab = { get: () => tab, set: (next: string) => void (tab = next) };
