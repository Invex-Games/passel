// @material/material-color-utilities 0.4.0 has ten relative imports without their `.js` extension (in
// color_spec_2025.js and the scheme_*.js files). Bundlers such as Vite and vitest resolve them, but Node's own ESM
// loader doesn't, so the scripts here, which run under plain Node, load this hook first with `--import`. It adds
// `.js` to extensionless relative imports made from inside that package, and touches nothing else.

import { registerHooks } from 'node:module';

const packagePath = '/node_modules/@material/material-color-utilities/';

registerHooks({
    resolve(specifier, context, nextResolve) {
        if (
            specifier.startsWith('.') &&
            !/\.[cm]?js$/.test(specifier) &&
            context.parentURL?.replaceAll('\\', '/').includes(packagePath)
        ) {
            return nextResolve(`${specifier}.js`, context);
        }

        return nextResolve(specifier, context);
    },
});
