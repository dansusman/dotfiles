export type Question = {
  text: string;
  options: { key: string; label: string; description: string }[];
  customKey?: string;
  multiSelect: boolean;
};

const OPTION = /^\s*(❯\s*)?(\d)\. (?:\[(.)\] )?(.+?)\s*$/;
const CUSTOM = "Type something else";

export function parseQuestion(screen: string): Question | undefined {
  const lines = screen.split("\n");
  const start = lines.findLastIndex((line) => /^\s*Ask(\s|$)/.test(line));
  const end = lines.findLastIndex((line) => line.includes("↑/↓ to navigate"));
  if (start < 0 || end < start) return undefined;

  let text: string[] = [];
  let options: Question["options"] = [];
  let multiSelect = false, cursor = false, describing = false;
  for (const line of lines.slice(start + 1, end)) {
    const match = line.match(OPTION);
    if (match && match[2] === "1" && options.length) {
      text = [...text, ...options.map((option) => `${option.key}. ${option.label} ${option.description}`.trim())];
      options = [];
    }
    if (match && Number(match[2]) === options.length + 1) {
      options.push({ key: match[2], label: match[4], description: "" });
      cursor ||= match[1] !== undefined;
      multiSelect ||= match[3] !== undefined;
      describing = true;
    } else if (!line.trim()) {
      describing = false;
    } else if (describing) {
      const option = options[options.length - 1];
      option.description = `${option.description} ${line.trim()}`.trim();
    } else if (!options.length) {
      text.push(line.trim());
    }
  }
  if (!cursor || !options.length) return undefined;
  const custom = options.find((option) => option.label === CUSTOM);
  return { text: text.join(" "), options: options.filter((option) => option !== custom), customKey: custom?.key, multiSelect };
}

export const sameQuestion = (a?: Question, b?: Question) => JSON.stringify(a) === JSON.stringify(b);
