import { parquetMetadata, parquetRead, parquetSchema } from 'hyparquet';
// Use hyparquet's built-in JS Snappy; the offline page doesn't allow WASM or fetch.
import { decompressBrotli } from 'hyparquet-compressors/src/brotli.js';
import { gunzip } from 'hyparquet-compressors/src/gzip.js';
import { decompressLz4, decompressLz4Raw } from 'hyparquet-compressors/src/lz4.js';
import { decompress as decompressZstd } from 'fzstd';

const compressors = { BROTLI: decompressBrotli, GZIP: (b, n) => gunzip(b, new Uint8Array(n)),
  LZ4: decompressLz4, LZ4_RAW: decompressLz4Raw, ZSTD: (b, n) => decompressZstd(b, new Uint8Array(n)) };
const maxBytes = 64 * 1024 * 1024;
window.renderParquet = async (base64, style) => {
  const file = Uint8Array.from(atob(base64), c => c.charCodeAt(0)).buffer;
  const metadata = parquetMetadata(file);
  const names = parquetSchema(metadata).children.map(c => c.element.name);
  const columns = names.slice(0, 64);
  const total = Number(metadata.num_rows), rowEnd = Math.min(500, total);
  let covered = 0, expanded = 0;
  for (const group of metadata.row_groups) {
    if (covered >= rowEnd) break;
    expanded += Number(group.total_byte_size);
    if (expanded > maxBytes) throw new Error('Row groups in this preview exceed 64 MiB uncompressed.');
    covered += Number(group.num_rows);
  }
  const content = document.getElementById('content');
  content.setAttribute('aria-label', 'Parquet preview');
  document.documentElement.style.setProperty('--background', style.background);
  document.documentElement.style.setProperty('--foreground', style.foreground);
  document.documentElement.style.colorScheme = style.dark ? 'dark' : 'light';
  const caption = document.createElement('p');
  caption.textContent = `Showing ${rowEnd} of ${total} rows · ${columns.length} of ${names.length} columns`;
  const table = document.createElement('table');
  function row(values, header = false) {
    const tr = table.insertRow();
    for (const value of values) {
      const cell = tr.appendChild(document.createElement(header ? 'th' : 'td'));
      const text = value instanceof Date ? value.toISOString() : typeof value === 'object' && value !== null
        ? JSON.stringify(value, (_, v) => typeof v === 'bigint' ? v.toString() : v) : String(value);
      cell.textContent = text.length > 500 ? text.slice(0, 500) + '…' : text;
    }
  }
  row(columns, true);
  if (rowEnd) await parquetRead({ file, metadata, columns, rowEnd, compressors, onComplete: rows => rows.forEach(r => row(r)) });
  content.replaceChildren(caption, table);
};
