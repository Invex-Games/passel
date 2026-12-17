// The app runs in the browser only: each page is prerendered as an empty shell for the static adapter, and the
// feed, which needs the API, loads once the page is open.
export const prerender = true;
export const ssr = false;
