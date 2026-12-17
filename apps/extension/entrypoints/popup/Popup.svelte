<!--
    The popup: the feed and the send field. While it is open it holds the event stream; it starts again from
    `resync` each time it opens, because Chrome stops a Manifest V3 service worker that only holds a stream.
-->
<script lang="ts">
    import { ApiClient, defaultDevUser, FeedStore } from '@passel/core';
    import { FeedScreen } from '@passel/ui/components';

    const user = import.meta.env.WXT_PASSEL_DEV_USER || defaultDevUser;
    const store = new FeedStore({ api: new ApiClient({ baseUrl: __PASSEL_API_ORIGIN__, user }) });
</script>

<FeedScreen {store} {user} size="compact" />
