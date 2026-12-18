<script lang="ts">
    import { ApiClient, defaultDevUser, FeedStore } from '@passel/core';
    import { FeedScreen, LegalLinks } from '@passel/ui/components';

    // The web app shares the API's origin, so it calls relative /api paths. Until Google sign-in arrives, it signs
    // in as a development user ([docs/api](../../../../docs/api/README.md#authentication)).
    const user = import.meta.env.VITE_PASSEL_DEV_USER || defaultDevUser;
    const store = new FeedStore({ api: new ApiClient({ user }) });
</script>

<FeedScreen {store} {user}>
    {#snippet footer()}
        <LegalLinks />
    {/snippet}
</FeedScreen>
