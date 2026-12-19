(function() {
    'use strict';

    if (window.__wereadNotesInterceptorInstalled) return;
    window.__wereadNotesInterceptorInstalled = true;

    var WEREAD_DOMAINS = ['i.weread.qq.com', 'weread.qq.com'];

    function parseWeReadURL(url) {
        if (!url) return null;
        try {
            var parsed = new URL(url, window.location || 'https://weread.qq.com/');
            var allowed = WEREAD_DOMAINS.some(function(d) {
                return parsed.hostname === d || parsed.hostname.endsWith('.' + d);
            });
            return allowed ? parsed : null;
        } catch (e) {
            return null;
        }
    }

    function classifyMessage(path, method, body) {
        var deleting = method === 'DELETE' || path.includes('delete') || path.includes('remove');

        if (path.includes('review') || path.includes('thought')) {
            if (deleting) return 'deleteThought';
            return path.includes('update') ? 'updateThought' : 'thought';
        }

        // A bookmarkId alone can also occur in read-only requests.
        if (body.bookmarkId && deleting) return 'deleteHighlight';
        if (body.bookmarkId && (path.includes('updatebookmark') ||
            (!body.markText && (body.style !== undefined || body.colorStyle !== undefined)))) {
            return 'updateHighlight';
        }
        if (body.markText) return 'highlight';
        if (body.reviewId && body.content) return 'thought';
        return null;
    }

    function sendToNative(type, url, method, body, readerPath) {
        try {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.notesCapture) {
                window.webkit.messageHandlers.notesCapture.postMessage({
                    type: type,
                    url: url,
                    method: method,
                    readerPath: readerPath || '',
                    timestamp: Date.now(),
                    body: body
                });
                console.log('[WeReadMac] Captured ' + type + ': ' + url);
            }
        } catch (e) {
            // Silently ignore errors to avoid disrupting the reading experience
        }
    }

    function tryParseJSON(str) {
        if (!str) return null;
        if (typeof str === 'object') return str;
        try { return JSON.parse(str); } catch (e) { return null; }
    }

    function tryDecodeBase64(str) {
        if (typeof str !== 'string' || str.length < 8 || str.length % 4 !== 0 ||
            !/^[A-Za-z0-9+/]+={0,2}$/.test(str)) return str;
        try {
            var binary = atob(str);
            if (btoa(binary) !== str) return str;
            var bytes = Uint8Array.from(binary, function(c) { return c.charCodeAt(0); });
            var decoded = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
            if (decoded.trim() && !/[\u0000-\u001f\u007f-\u009f]/.test(decoded)) return decoded;
        } catch (e) {
            // Plain text can look like Base64 without being valid UTF-8.
        }
        return str;
    }

    function decodePayloadFields(body) {
        var decoded = Object.assign({}, body);
        ['markText', 'content', 'abstract', 'chapterTitle', 'bookTitle', 'bookAuthor'].forEach(function(key) {
            if (typeof decoded[key] === 'string') decoded[key] = tryDecodeBase64(decoded[key]);
        });
        return decoded;
    }

    function isSuccessStatus(status) {
        return status >= 200 && status < 300;
    }

    function stringId(value) {
        return typeof value === 'string' || typeof value === 'number' ? String(value) : '';
    }

    function isSuccessJSON(data) {
        // A login page or an unreadable response cannot confirm a write.
        if (!data || typeof data !== 'object' || Array.isArray(data)) return false;
        return ['errcode', 'errCode'].every(function(key) {
            return data[key] === undefined || data[key] === 0 || data[key] === '0';
        });
    }

    async function readResponse(response) {
        if (!isSuccessStatus(response.status)) return null;
        if (response.status === 204 || response.status === 205) return {};
        return response.json();
    }

    var bookInfoCache = Object.create(null);
    var chapterCache = Object.create(null);

    async function fetchBookInfo(bookId, readerPath) {
        if (!bookId || bookInfoCache[bookId]) return;
        bookInfoCache[bookId] = true;
        var infoUrl = '/web/book/info?bookId=' + encodeURIComponent(bookId);
        try {
            var response = await origFetch.call(window, infoUrl, { method: 'GET', credentials: 'include' });
            var info = await readResponse(response);
            if (!isSuccessJSON(info) || typeof info.title !== 'string' || !info.title.trim()) {
                delete bookInfoCache[bookId];
                return;
            }
            sendToNative('bookInfo', infoUrl, 'GET', {
                bookId: bookId,
                title: info.title,
                author: info.author || '',
                cover: info.cover || '',
                publisher: info.publisher || '',
                isbn: info.isbn || ''
            }, readerPath);
        } catch (e) {
            delete bookInfoCache[bookId];
        }
    }

    async function fetchChapterInfos(bookId, includeCached) {
        if (!bookId) return;
        var chapterUrl = '/web/book/chapterInfos';
        // A later page of reviews can arrive after the first chapter lookup completed.
        if (chapterCache[bookId]) {
            if (includeCached && chapterCache[bookId] !== true) {
                sendToNative('chapterInfos', chapterUrl, 'POST', { bookId: bookId, chapters: chapterCache[bookId] });
            }
            return;
        }
        chapterCache[bookId] = true;
        try {
            var response = await origFetch.call(window, chapterUrl, {
                method: 'POST',
                credentials: 'include',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ bookIds: [bookId], sinces: {}, bookVersions: {} })
            });
            var result = await readResponse(response);
            var book = isSuccessJSON(result) && Array.isArray(result.data) && result.data[0];
            var chapters = Object.create(null);
            if (book && Array.isArray(book.updated)) {
                book.updated.forEach(function(ch) {
                    if (ch && ch.chapterUid != null && typeof ch.title === 'string' && ch.title.trim()) {
                        chapters[String(ch.chapterUid)] = ch.title;
                    }
                });
            }
            if (!Object.keys(chapters).length) {
                delete chapterCache[bookId];
                return;
            }
            chapterCache[bookId] = chapters;
            sendToNative('chapterInfos', chapterUrl, 'POST', { bookId: bookId, chapters: chapters });
        } catch (e) {
            delete chapterCache[bookId];
        }
    }

    function sendAnnotation(type, url, method, body, readerPath) {
        var chapters = chapterCache[body.bookId];
        if (!body.chapterTitle && chapters && chapters[body.chapterUid]) {
            body.chapterTitle = chapters[body.chapterUid];
        }
        sendToNative(type, url, method, body, readerPath);
        // Enqueue the annotation before even a very fast metadata response.
        if (type === 'highlight' || type === 'thought') {
            fetchBookInfo(body.bookId, readerPath);
            fetchChapterInfos(body.bookId);
        }
    }

    function isPersonalReviewList(params, body) {
        var mine = params.getAll('mine');
        var types = params.getAll('listType');
        if (body.mine !== undefined) mine.push(stringId(body.mine));
        if (body.listType !== undefined) types.push(stringId(body.listType));
        // Explicit public or conflicting flags always win, even with listType=11.
        return (mine.length > 0 || types.length > 0)
            && mine.every(function(value) { return value === '1'; })
            && types.every(function(value) { return value === '11'; });
    }

    // Return a callback for a confirmed response, or null for requests we can ignore.
    function prepareCapture(url, method, rawBody, readerPath) {
        var parsed = parseWeReadURL(url);
        if (!parsed) return null;
        var path = parsed.pathname.toLowerCase();
        if (path.includes('bookmarklist')) {
            // A reader can have local notes even when this delta is empty or still in flight.
            if (readerPath.startsWith('/web/reader/')) {
                var bookId = parsed.searchParams.get('bookId')
                    || (tryParseJSON(rawBody) || {}).bookId;
                if (bookId) sendToNative('readingBook', url, method, { bookId: bookId }, readerPath);
            }
            return function(data) {
                var updated = Array.isArray(data.updated) ? data.updated : [];
                if (!updated.length && !(Array.isArray(data.removed) && data.removed.length)) return;
                // Each response can carry a different delta, including just removals.
                sendToNative('bookmarkList', url, method, data, readerPath);
                if (updated[0]) fetchBookInfo(updated[0].bookId, readerPath);
            };
        }
        if (path.includes('review/list')) {
            // Never let a public list POST fall through to the generic review write handler.
            if ((method !== 'GET' && method !== 'POST') || !/\/review\/list\/?$/.test(path)) return null;
            var request = tryParseJSON(rawBody) || {};
            if (!isPersonalReviewList(parsed.searchParams, request)) return null;

            var requestedBookId = parsed.searchParams.get('bookId') || stringId(request.bookId);
            if (requestedBookId && readerPath.startsWith('/web/reader/')) {
                sendToNative('readingBook', url, method, { bookId: requestedBookId }, readerPath);
            }
            return function(data) {
                var reviews = Array.isArray(data.reviews) ? data.reviews : [];
                if (!reviews.length && !(Array.isArray(data.removed) && data.removed.length)) return;
                // List fields are already plaintext. Some responses leave the book ID in the request.
                if (!data.bookId && requestedBookId) data = Object.assign({}, data, { bookId: requestedBookId });
                sendToNative('reviewList', url, method, data, readerPath);
                if (reviews.length) {
                    var id = data.bookId || reviews[0]?.review?.bookId || reviews[0]?.bookId;
                    fetchBookInfo(id, readerPath);
                    fetchChapterInfos(id, true);
                }
            };
        }
        if (method === 'GET' || method === 'HEAD') return null;

        var body = tryParseJSON(rawBody);
        if (!body || typeof body !== 'object') return null;
        var type = classifyMessage(path, method, body);
        if (!type) return null;
        body = decodePayloadFields(body);

        return function(data) {
            if (type === 'thought') {
                var reviewId = stringId(data.reviewId) || stringId(data.review?.reviewId);
                if (reviewId) body.reviewId = reviewId;
            } else if (type === 'highlight') {
                var updated = Array.isArray(data.updated) ? data.updated[0] : null;
                var bookmarkId = stringId(data.bookmark?.bookmarkId)
                    || stringId(updated?.bookmarkId) || stringId(data.bookmarkId);
                if (bookmarkId) body.bookmarkId = bookmarkId;
            }
            sendAnnotation(type, url, method, body, readerPath);
        };
    }

    // Patch XMLHttpRequest. Read the capture for the current send, even if an
    // aborted XMLHttpRequest was opened again without firing load.
    var origOpen = XMLHttpRequest.prototype.open;
    var origSend = XMLHttpRequest.prototype.send;

    function onLoad() {
        var capture = this.__wr_capture;
        this.__wr_capture = null;
        if (!capture || !isSuccessStatus(this.status)) return;
        var data;
        if (this.status === 204 || this.status === 205) {
            data = {};
        } else if (this.responseType === 'json') {
            data = this.response;
        } else if (!this.responseType || this.responseType === 'text') {
            data = tryParseJSON(this.responseText);
        }
        if (isSuccessJSON(data)) capture(data);
    }

    XMLHttpRequest.prototype.open = function(method, url) {
        this.__wr_method = String(method).toUpperCase();
        this.__wr_url = String(url);
        this.__wr_capture = null;
        return origOpen.apply(this, arguments);
    };

    XMLHttpRequest.prototype.send = function(data) {
        this.__wr_capture = prepareCapture(this.__wr_url || '', this.__wr_method, data, window.location.pathname);
        if (this.__wr_capture) this.addEventListener('load', onLoad, { once: true });
        return origSend.apply(this, arguments);
    };

    // Patch fetch while preserving access to the original implementation.
    var origFetch = window.fetch;
    window.__origFetch = origFetch;
    window.fetch = function(input, init) {
        var url = typeof input === 'string' ? input : (input && (input.url || input.href)) || '';
        var method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
        var rawBody = init && init.body;
        var readerPath = window.location.pathname;
        var capture;
        if (rawBody == null && input && typeof input.clone === 'function' &&
            method !== 'GET' && method !== 'HEAD' && parseWeReadURL(url)) {
            // Clone before fetch consumes the original Request stream.
            try {
                capture = input.clone().text().then(function(text) {
                    return prepareCapture(url, method, text, readerPath);
                }).catch(function() { return null; });
            } catch (e) {
                // Leave a used or locked Request to the page's fetch implementation.
            }
        } else {
            capture = prepareCapture(url, method, rawBody, readerPath);
        }

        var result = origFetch.apply(this, arguments);
        if (capture) {
            // Observe a clone without delaying or consuming the page's response.
            result.then(async function(response) {
                if (!isSuccessStatus(response.status)) return;
                var [onSuccess, data] = await Promise.all([capture, readResponse(response.clone())]);
                if (onSuccess && isSuccessJSON(data)) onSuccess(data);
            }).catch(function() {});
        }
        return result;
    };

    console.log('[WeReadMac] Notes interceptor installed');
})();
