// The background service worker. It holds no event stream (an open page does: docs/api/README.md#reading-the-stream).
// It sends from the context menu and the keyboard command, and reports its own unhandled errors.

import { browser } from 'wxt/browser';
import { defineBackground } from 'wxt/utils/define-background';
import { createApiClient } from '../src/api.ts';
import { createBadgeFeedback } from '../src/badge.ts';
import { sendFromBackground } from '../src/background-send.ts';
import { startErrorReporting } from '../src/error-reporting.ts';
import { httpUrlPatterns, menuItems, menuTarget, sendTabCommand, tabTarget, type SendTarget } from '../src/send-targets.ts';

export default defineBackground(() => {
    // Chrome only delivers a service worker's events to listeners added in its first run, so this is synchronous.
    const reporter = startErrorReporting({
        production: import.meta.env.PROD,
        version: browser.runtime.getManifest().version,
        apiOrigin: __PASSEL_API_ORIGIN__,
        origin: self.location.origin,
        target: self,
    });
    const report = (error: unknown) => {
        console.error(error);
        void reporter?.report(error);
    };

    const api = createApiClient();
    const badgeFeedback = createBadgeFeedback({ action: browser.action });
    const send = (target: SendTarget, tabId: number | undefined) =>
        sendFromBackground(target, tabId, { api, feedback: badgeFeedback, report });

    // Chrome keeps the menu between the worker's runs, so it is built once, when the extension is installed or
    // updated.
    browser.runtime.onInstalled.addListener(() => {
        void createMenu().catch(report);
    });

    browser.contextMenus.onClicked.addListener((click, tab) => {
        void send(menuTarget(click, tab), tab?.id);
    });

    // The command grants activeTab for the tab it was pressed on, so the tab's URL and title are filled in.
    browser.commands.onCommand.addListener((command, tab) => {
        if (command === sendTabCommand) void send(tabTarget(tab), tab?.id);
    });
});

async function createMenu(): Promise<void> {
    await browser.contextMenus.removeAll();
    // Three items rather than one, so a selection inside a link offers both, and each says what it sends.
    browser.contextMenus.create({
        id: menuItems.page,
        title: 'Send this page to Passel',
        contexts: ['page'],
        documentUrlPatterns: httpUrlPatterns,
    });
    browser.contextMenus.create({
        id: menuItems.link,
        title: 'Send link to Passel',
        contexts: ['link'],
        targetUrlPatterns: httpUrlPatterns,
    });
    browser.contextMenus.create({
        id: menuItems.selection,
        title: 'Send “%s” to Passel',
        contexts: ['selection'],
    });
}
