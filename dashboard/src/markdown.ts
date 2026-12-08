import MarkdownIt from "markdown-it";

let icons = import.meta.glob<string>("./icons/*.svg", {
  query: "?inline",
  import: "default",
  eager: true,
});

export let markdown = new MarkdownIt({ linkify: true });

let icon = (path: string, alt: string) =>
  `<img class="status-icon" src="${icons[`./${path}`]}" alt="${markdown.utils.escapeHtml(alt)}" width="14" height="14">`;

markdown.renderer.rules.image = (tokens, index) =>
  icon(String(tokens[index].attrGet("src")), tokens[index].content);

let plans: Record<string, string> = {
  Yes: "yes",
  Undecided: "undecided",
  No: "no",
};

markdown.renderer.rules.td_open = (tokens, index, options, env, renderer) => {
  let plan = plans[tokens[index + 1].content];

  if (plan && tokens[index + 3].type === "tr_close")
    tokens[index].attrSet("data-plan", plan);

  // The Desktop column, second to last, shows Yes as the same green circle as the Theseus column.
  let isDesktop = tokens[index + 6]?.type === "tr_close";

  if (!isDesktop || tokens[index + 1].content !== "Yes")
    return renderer.renderToken(tokens, index, options);

  tokens[index + 1].children = [];
  return (
    renderer.renderToken(tokens, index, options) + icon("icons/full.svg", "Yes")
  );
};
