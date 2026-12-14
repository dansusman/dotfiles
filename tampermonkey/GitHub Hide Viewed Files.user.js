// ==UserScript==
// @name         GitHub Hide Viewed Files
// @namespace    http://tampermonkey.net/
// @version      1.1
// @description  Open PR changes with viewed files hidden unless the URL already says otherwise
// @author       Dan Susman
// @match        https://github.com/*
// @grant        none
// @run-at       document-start
// ==/UserScript==

(function () {
    'use strict';

    const PARAM = 'show-viewed-files';
    let lastHref = null;

    function check() {
        if (location.href === lastHref) return;
        lastHref = location.href;
        if (!/^\/[^/]+\/[^/]+\/pull\/\d+\/(changes|files)/.test(location.pathname)) return;
        const url = new URL(location.href);
        if (url.searchParams.has(PARAM)) return;
        url.searchParams.set(PARAM, 'false');
        console.log('[hide-viewed] redirecting to', url.toString());
        location.replace(url.toString());
    }

    check();
    setInterval(check, 300);
})();
