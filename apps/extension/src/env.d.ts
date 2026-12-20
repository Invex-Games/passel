/** The API's origin, from WXT_PASSEL_API_URL at build time (see src/config.ts). */
declare const __PASSEL_API_ORIGIN__: string;

/** How the extension signs in, from WXT_PASSEL_AUTH and the build mode at build time (see src/config.ts). */
declare const __PASSEL_AUTH__: 'google' | 'dev';

interface ImportMetaEnv {
    /** The development user to sign in as (`Authorization: Dev <user>`). `dev` when unset. */
    readonly WXT_PASSEL_DEV_USER?: string;
    /** `google` or `dev`: how a development build signs in. A production build always signs in with Google. */
    readonly WXT_PASSEL_AUTH?: string;
}
