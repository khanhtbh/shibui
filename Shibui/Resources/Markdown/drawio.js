// Loaded before draw.io's viewer: point every asset path at the bundle, never at diagrams.net.
window.STENCIL_PATH = 'stencils';
window.SHAPES_PATH = 'shapes';
window.GRAPH_IMAGE_PATH = 'img';
window.IMAGE_PATH = 'images';
window.mxBasePath = 'mxgraph';
window.mxImageBasePath = 'mxgraph/images';
window.mxLoadResources = false;
window.mxLoadStylesheets = false;

// The draw.io XML travels as an argument, never as markup. The viewer draws every page,
// with a page picker for multi-page files; links and editing stay off.
window.renderDrawio = async source => {
  const content = document.getElementById('content');
  content.replaceChildren();
  // Some generators write image=data:image/png;base64,... but ";" ends a draw.io style entry, so
  // draw.io itself drops that icon. Use the form draw.io writes (no ";base64") to show it anyway.
  // ponytail: plain XML only; compressed pages keep the broken icon.
  source = source.replace(/(image=data:image\/[\w.+-]+);base64,/g, '$1,');
  const xml = mxUtils.parseXml(source).documentElement;
  if (!xml || xml.nodeName === 'parsererror' || xml.getElementsByTagName('parsererror').length)
    throw new Error('The file is not valid draw.io XML.');
  if (xml.nodeName !== 'mxfile' && xml.nodeName !== 'mxGraphModel')
    throw new Error('The file contains no diagram pages.');
  const holder = document.createElement('div');
  content.append(holder);
  const viewer = new GraphViewer(holder, xml, {
    highlight: '#0000ff', nav: true, lightbox: false, edit: null, resize: true,
    toolbar: 'pages zoom layers', 'toolbar-nohide': true, 'auto-fit': true
  });
  return { pages: viewer.diagrams ? viewer.diagrams.length : 1, cells: Object.keys(viewer.graph.getModel().cells).length };
};
