/// <reference types="@unplugin-pwa/core/client" />
/// <reference types="@unplugin-pwa/core/info" />

declare global {
    namespace App {}
}

interface ImportMetaEnv {
    /** The development user to sign in as (`Authorization: Dev <user>`). `dev` when unset. */
    readonly VITE_PASSEL_DEV_USER?: string;
}

export {};
