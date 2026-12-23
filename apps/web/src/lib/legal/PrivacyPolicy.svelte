<!--
    The privacy policy, served at /privacy. It describes Passel at launch, from docs/decisions/ 0005, 0009, 0010,
    0011, 0012, 0014 and 0018. Change `privacyUpdated` with the text, and have the owner approve any change in wording.
-->
<script lang="ts">
    import LegalPage from './LegalPage.svelte';
    import { contact, privacyUpdated } from './legal.ts';
</script>

<LegalPage title="Privacy policy" updated={privacyUpdated}>
    {#snippet summary()}
        <ul>
            <li>Passel keeps what you send so it can reach your other devices, and what it needs to sign you in.</li>
            <li>No ads, no tracking, and we never sell your data.</li>
            <li>Delete your account at any time and your data goes at once. Backups age out within 90 days.</li>
        </ul>
    {/snippet}

    <h2>Who we are</h2>
    <p>
        Passel is run by Invex Games (“we”). We decide how your data is used and are responsible for it. Ask us
        anything about it at <a href="mailto:{contact.privacy}">{contact.privacy}</a>.
    </p>

    <h2>What we keep</h2>
    <ul>
        <li>
            <strong>Your Google account details.</strong> When you sign in with Google, we receive your name, email
            address, profile picture and Google’s ID for your account. We use them to sign you in and to show which
            account you are using. We never see your Google password.
        </li>
        <li>
            <strong>What you send.</strong> The links, notes and files you send, and details about each one: when it
            was sent, which of your devices sent it, and for a file its name, type and size.
        </li>
        <li>
            <strong>Your devices.</strong> A record of each device you sign in on, so that what you send reaches it. On
            Android this includes a push token, which lets us tell the app that something new has arrived or that
            something was deleted. Each device is listed with the name it gives itself, which kind of app it is, and
            when it was last used, so you can see your devices and sign any of them out.
        </li>
        <li>
            <strong>Error reports.</strong> When one of the apps hits an error, it sends us the kind of error, such as
            “TypeError”, where in the code it happened and the app’s version. Never the error’s own message, never what
            you sent, and never your sign-in details.
        </li>
        <li>
            <strong>Server logs.</strong> Our server records the requests it handles, such as when each one came, the
            IP address it came from and whether it worked, so we can keep Passel running and find problems. Logs never
            contain what you send.
        </li>
    </ul>

    <h2>What we don’t do</h2>
    <ul>
        <li>No ads, no analytics and no tracking, in the apps or on the web.</li>
        <li>We never sell your data, or share it for marketing.</li>
        <li>
            We don’t look at what you send, except to deal with a report of abuse or when the law requires it.
        </li>
    </ul>

    <h2>Where it is kept</h2>
    <p>
        Your data is kept on our server in Australia. Every night it is backed up: the backup is encrypted before it
        leaves the server, and stored with Microsoft Azure in its Australia East region. If you use Passel from
        outside Australia, your data travels to Australia and is stored there.
    </p>

    <h2>Who else handles it</h2>
    <p>We use a few services to run Passel. Each sees only what it needs.</p>
    <ul>
        <li>
            <strong>Google</strong> signs you in, and its Firebase Cloud Messaging delivers push messages to the
            Android app. A push message carries none of what you sent: only ids and the kind of item, so the app can
            tell you what kind of thing has arrived, or only ids when something was deleted. Google never sees your
            notes, links or files.
        </li>
        <li><strong>Microsoft Azure</strong> stores our backups, which are encrypted so that Microsoft can’t read them.</li>
        <li>
            <strong>Forward Email</strong> passes on the email you send to {contact.privacy} or {contact.abuse}.
        </li>
        <li>
            <strong>UptimeRobot</strong> and <strong>Healthchecks.io</strong> check that Passel and its backups are
            working. They receive no data about you.
        </li>
    </ul>
    <p>We share your data with anyone else only when the law requires it.</p>

    <h2>How long we keep it</h2>
    <ul>
        <li>Your account and what you send: until you delete them.</li>
        <li>Server logs and error reports: 14 days.</li>
        <li>Backups: up to 90 days, so anything you delete is gone from them within 90 days.</li>
    </ul>

    <h2>Your choices</h2>
    <ul>
        <li>
            <strong>Export.</strong> Download everything you have sent from the web app: your items as a JSON file
            and your files as a zip.
        </li>
        <li><strong>Delete an item</strong> at any time. It goes from all your devices at once.</li>
        <li>
            <strong>Delete your account</strong> in the Android app or the web app. Your account, items, files,
            devices and push tokens are deleted at once. Copies in our backups are gone within 90 days.
        </li>
        <li>
            <strong>Ask us.</strong> Email <a href="mailto:{contact.privacy}">{contact.privacy}</a> to find out what
            we hold about you, to correct it, or to raise a concern. You can also complain to the
            <a href="https://www.oaic.gov.au/">Office of the Australian Information Commissioner</a>, or to the privacy
            regulator where you live.
        </li>
    </ul>

    <h2>Changes</h2>
    <p>
        When we change this policy, we change the date at the top. If a change matters, we tell you in Passel before it
        takes effect.
    </p>
</LegalPage>
