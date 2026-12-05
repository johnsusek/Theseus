import MarkdownIt from "markdown-it";

let icons = import.meta.glob<string>("./icons/*.svg", {
  query: "?inline",
  import: "default",
  eager: true,
});

export let markdown = new MarkdownIt({ linkify: true });

markdown.renderer.rules.image = (tokens, index) => {
  let token = tokens[index];
  let source = icons[`./${token.attrGet("src")}`];
  return `<img class="status-icon" src="${source}" alt="${markdown.utils.escapeHtml(token.content)}" width="14" height="14">`;
};

let plans: Record<string, string> = {
  Yes: "yes",
  Undecided: "undecided",
  No: "no",
};

markdown.renderer.rules.td_open = (tokens, index, options, env, renderer) => {
  let plan = plans[tokens[index + 1].content];

  if (plan && tokens[index + 3].type === "tr_close")
    tokens[index].attrSet("data-plan", plan);

  return renderer.renderToken(tokens, index, options);
};
