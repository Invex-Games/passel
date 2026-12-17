// Writes every output generated from the tokens: the colour roles as TypeScript, the CSS custom properties, the
// Tailwind theme and the Flutter app's Dart constants. Run it after changing anything in src/tokens:
//
//   npm run generate --workspace @passel/ui

import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { renderAll, repositoryRoot } from './render.ts';

for (const [path, content] of renderAll()) {
    const file = join(repositoryRoot, path);

    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, content);
    console.log(`wrote ${path}`);
}
