// The Vite configuration for `npm run docs`, which serves docs/ as it is. As a multi-page app, Vite answers a
// missing file with 404, as a static host does, so Docsify shows docs/_404.md rather than the site's index.html.
import { defineConfig } from 'vite';

export default defineConfig({
    appType: 'mpa',
    server: { port: 3001, strictPort: true },
});
