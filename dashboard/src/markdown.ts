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
