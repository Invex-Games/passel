<!--
    The terms of use, served at /terms. Change `termsUpdated` with the text, and have the owner approve any change in
    wording.
-->
<script lang="ts">
    import LegalPage from './LegalPage.svelte';
    import { contact, termsUpdated } from './legal.ts';
</script>

<LegalPage title="Terms of use" updated={termsUpdated}>
    {#snippet summary()}
        <ul>
            <li>Passel is free, for sending your own things between your own devices.</li>
            <li>Don’t use it for anything illegal or harmful.</li>
            <li>It comes as is, and we may suspend accounts that abuse it.</li>
        </ul>
    {/snippet}

    <h2>These terms</h2>
    <p>
        These terms are between you and Invex Games (“we”), who run Passel. By using Passel you agree to them, and to
        our <a href="/privacy">privacy policy</a>.
    </p>

    <h2>Your account</h2>
    <ul>
        <li>
            You sign in with a Google account. You are responsible for what is sent from your account, so keep your
            devices and your Google account secure.
        </li>
        <li>Passel has room for 100 accounts. Once they are taken, no new accounts can be made.</li>
    </ul>

    <h2>What you send</h2>
    <ul>
        <li>
            What you send stays yours. You let us store it, deliver it to your devices and back it up, only so that
            Passel works.
        </li>
        <li>Passel limits how much you can send and store, and we may change those limits.</li>
    </ul>

    <h2>Acceptable use</h2>
    <p>Don’t use Passel to:</p>
    <ul>
        <li>store or send anything illegal, including anything that infringes someone else’s rights;</li>
        <li>send malware, or attack, overload or probe Passel or the people who use it;</li>
        <li>host files for the public or distribute content to others;</li>
        <li>get into an account that isn’t yours, or get around Passel’s limits.</li>
    </ul>

    <h2>Reporting abuse</h2>
    <p>
        If you think Passel is being used to break these terms or the law, email
        <a href="mailto:{contact.abuse}">{contact.abuse}</a> with what you found. We look into every report.
    </p>

    <h2>Suspending accounts and ending Passel</h2>
    <ul>
        <li>
            We may suspend or close an account that breaks these terms or puts Passel or others at risk. Where we can,
            we tell you why first.
        </li>
        <li>You can stop using Passel and delete your account at any time.</li>
        <li>
            We may end Passel. If we do, we tell you in advance, with time to export what you have sent.
        </li>
    </ul>

    <h2>No warranty</h2>
    <p>
        Passel is a free service, provided as is. We work to keep it running and your data safe, but we can’t promise
        it will always be available, free of errors, or that nothing will ever be lost. Keep your own copy of anything
        important.
    </p>
    <p>
        As far as the law allows, we are not liable for any loss or damage from using Passel. Nothing in these terms
        takes away rights you have under the Australian Consumer Law, or other laws that can’t be excluded.
    </p>

    <h2>Changes</h2>
    <p>
        When we change these terms, we change the date at the top. If a change matters, we tell you in Passel before it
        takes effect.
    </p>

    <h2>Law</h2>
    <p>These terms are governed by the law of Queensland, Australia, and its courts settle any dispute about them.</p>

    <h2>Contact</h2>
    <p>
        Abuse reports: <a href="mailto:{contact.abuse}">{contact.abuse}</a>. Anything about your data:
        <a href="mailto:{contact.privacy}">{contact.privacy}</a>.
    </p>
</LegalPage>
