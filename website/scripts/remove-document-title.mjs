// Page layouts supply the accessible h1; source Markdown may have its own title.
export default function removeDocumentTitle() {
  return (tree) => {
    tree.children = tree.children.filter(
      (node) => !(node.type === "heading" && node.depth === 1),
    );
  };
}
