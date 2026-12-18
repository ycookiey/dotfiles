// Run in the browser console (or a page-scripting tool) on a github.com pull request page and on
// the preview of the same pull request, at the same window width. Prints the first comment body's
// width, height and the height and offset of each top-level block, so the two can be compared
// line by line. Equal numbers mean the body wraps and spaces the same way.
(() => {
  const mb = document.querySelector('.markdown-body');
  if (!mb) return 'no .markdown-body on this page';
  const r = mb.getBoundingClientRect();
  const blocks = [...mb.children].map(e => {
    const b = e.getBoundingClientRect();
    return `${e.tagName}:${Math.round(b.height)}@${Math.round(b.top - r.top)}`;
  });
  return JSON.stringify({ window: innerWidth, width: Math.round(r.width), height: Math.round(r.height), blocks });
})();
