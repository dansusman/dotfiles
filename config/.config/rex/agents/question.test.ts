import { expect, test } from "bun:test";
import { parseQuestion } from "./question";

const FOOTER = "  ↑/↓ to navigate · enter to select · esc to cancel";

test("reads a single choice question", () => {
  expect(parseQuestion(`❯ earlier text\n  Ask · Fruit\n\n  Which fruit should\n  I use?\n  ❯ 1. Mango\n       sweet and\n       ripe\n    2. Kiwi\n    3. Type something else\n\n${FOOTER}`)).toEqual({
    text: "Which fruit should I use?",
    options: [{ key: "1", label: "Mango", description: "sweet and ripe" }, { key: "2", label: "Kiwi", description: "" }],
    customKey: "3",
    multiSelect: false,
  });
});

test("reads the submit step and flags multiple choice", () => {
  const submit = parseQuestion(`  Ask  Size ✔   Submit\n\n  Size:      medium\n\n  ❯ 1. Submit answers\n    2. Cancel\n\n${FOOTER}`);
  expect(submit?.options.map((option) => option.label)).toEqual(["Submit answers", "Cancel"]);
  expect(submit?.customKey).toBeUndefined();
  expect(parseQuestion(`  Ask  Toppings\n\n  Toppings?\n  ❯ 1. [✔] Nuts\n    2. [ ] Mint\n       Next\n\n${FOOTER}`)?.multiSelect).toBe(true);
});

test("a numbered list inside the question is not an option", () => {
  const question = parseQuestion(`  Ask · Plan\n\n  Pick one:\n  1. Not an option\n\n  ❯ 1. Yes\n    2. No\n\n${FOOTER}`);
  expect(question?.text).toBe("Pick one: 1. Not an option");
  expect(question?.options.map((option) => option.label)).toEqual(["Yes", "No"]);
});

test("ignores a screen without an open question", () => {
  expect(parseQuestion("  Ask me anything\n❯ ")).toBeUndefined();
});
