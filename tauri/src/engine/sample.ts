// A made-up engine, for the browser preview and the tests.

import { newEngine, type Engine } from "./model";

export function sampleEngine(repo = "/sample/quietbill"): Engine {
  return {
    ...newEngine("product-care", repo, "quietbill"), sample: true, spentCents: 769,
    items: [
      { id: "csv", title: "Export invoices as CSV", from: "From a GitHub issue", stage: 1, state: "run", note: "Writing code", cents: 210 },
      { id: "tokyo", title: "Due date is wrong in Tokyo", from: "From an error, 12 times", stage: 2, state: "fail", note: "Tests failed, try 2 of 3", cents: 225 },
      {
        id: "webhook", title: "Retry the payment webhook", from: "From an error", stage: 3, state: "ask", note: "Waiting for you", cents: 140,
        ask: { kind: "Risky merge", title: "Payment webhook now retries", detail: "41 of 41 tests pass. Your gate on billing asks for your eyes.", yes: "Merge change", then: "advance" },
      },
      { id: "remind", title: "Remind a client again", from: "From a customer email", stage: 4, state: "idle", note: "Shipped 6h ago", cents: 194 },
    ],
    inbox: [{ id: "dark", title: "Dark mode for invoices", from: "GitHub issue, 3 reactions" }, { id: "pdf", title: "PDF cuts off long names", from: "Error, 2 times" }],
  };
}
