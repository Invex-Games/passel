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
}

export {};
