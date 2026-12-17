/** The API's origin, from WXT_PASSEL_API_URL at build time (see src/config.ts). */
declare const __PASSEL_API_ORIGIN__: string;

interface ImportMetaEnv {
    /** The development user to sign in as (`Authorization: Dev <user>`). `dev` when unset. */
    readonly WXT_PASSEL_DEV_USER?: string;
}
