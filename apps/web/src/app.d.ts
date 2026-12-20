/// <reference types="@unplugin-pwa/core/client" />
/// <reference types="@unplugin-pwa/core/info" />

declare global {
    namespace App {}

    /** The app's version, from PASSEL_VERSION at build time (see vite.config.ts). */
    const __PASSEL_VERSION__: string;
}

interface ImportMetaEnv {
    /** The development user to sign in as (`Authorization: Dev <user>`). `dev` when unset. */
    readonly VITE_PASSEL_DEV_USER?: string;
    /** `google` signs a development build in with Google; production builds always do (see lib/dev-config.ts). */
    readonly VITE_PASSEL_AUTH?: string;
}

export {};
