// Run after scripts/build-workbench.sh with Chrome installed on the build Mac.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { chromium, devices } = require('../.build/code-oss-1.96.4/node_modules/playwright');

const assets = process.argv[2] ? path.resolve(process.argv[2]) : path.resolve(__dirname, '../.build/workbench');
const mime = { '.css': 'text/css', '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json' };
const server = http.createServer((request, response) => {
    const url = new URL(request.url, 'http://localhost');
    const resource = path.resolve(assets, '.' + decodeURIComponent(url.pathname));
    if (!resource.startsWith(assets + path.sep) || !fs.existsSync(resource) || !fs.statSync(resource).isFile()) {
        response.writeHead(404).end();
        return;
    }
    response.setHeader('Content-Type', mime[path.extname(resource)] || 'application/octet-stream');
    fs.createReadStream(resource).pipe(response);
});

async function verify() {
    await new Promise((resolve, reject) => server.once('error', reject).listen(0, '127.0.0.1', resolve));
    const browser = await chromium.launch({ channel: 'chrome' });
    try {
        const page = await browser.newPage({ ...devices['iPhone 13'] });
        const cdp = await page.context().newCDPSession(page);
        const original = Array.from({ length: 60 }, (_, i) => 'Line ' + (i + 1) + ' here').join('\n');
        let file = original;
        let clipboard = '';
        let ready = false;
        let terminalID;
        let terminalInput = '';
        let terminalOutput = '';
        let terminalSize;
        let terminalExit;
        await page.exposeFunction('workspaceFixture', ({ action, path, data, text, id, columns, rows }) => {
            switch (action) {
            case 'ready': ready = true; return { value: null };
            case 'stat': return { value: { type: path?.endsWith('example.txt') ? 1 : 2, ctime: 1, mtime: 1, size: file.length } };
            case 'readdir': return { value: [['example.txt', 1]] };
            case 'read': return { value: { data: Buffer.from(file).toString('base64'), version: file.length.toString() } };
            case 'write': file = Buffer.from(data, 'base64').toString(); return { value: file.length.toString() };
            case 'writeEditorClipboard': clipboard = text; return { value: null };
            case 'readEditorClipboard': return { value: clipboard };
            case 'fileSearch':
            case 'textSearch': return { value: [] };
            case 'terminalStart':
                terminalID = id;
                terminalSize = [columns, rows];
                terminalOutput = 'Linux fixture ready\r\n';
                return { value: null };
            case 'terminalRead': {
                assert.equal(id, terminalID);
                const output = terminalOutput;
                terminalOutput = '';
                return { value: { data: Buffer.from(output).toString('base64'), exitCode: terminalExit } };
            }
            case 'terminalWrite': {
                assert.equal(id, terminalID);
                const bytes = Buffer.from(data, 'base64');
                terminalInput += bytes.toString();
                return { value: bytes.length };
            }
            case 'terminalResize':
                assert.equal(id, terminalID);
                terminalSize = [columns, rows];
                return { value: null };
            case 'terminalClose':
                assert.equal(id, terminalID);
                terminalID = undefined;
                return { value: null };
            default: return { value: null };
            }
        });
        await page.addInitScript(() => {
            window.webkit = { messageHandlers: { workspace: { postMessage: args => window.workspaceFixture(args) } } };
        });
        await page.goto('http://127.0.0.1:' + server.address().port + '/index.html?project=Demo');
        const deadline = Date.now() + 30000;
        while (!ready && Date.now() < deadline) { await new Promise(resolve => setTimeout(resolve, 100)); }
        assert(ready, 'The actual workbench bundle did not start.');
        await page.evaluate(() => window.mobileCommand('open', '/Demo/example.txt'));
        const line = n => page.locator('.part.editor .view-line')
            .filter({ hasText: new RegExp('^Line\\s+' + n + '\\s+here$') }).first();
        try { await line(1).waitFor({ timeout: 12000 }); } catch (error) {
            console.error('Editor lines:', await page.locator('.part.editor .view-line').allTextContents());
            console.error('Workbench notifications:', await page.locator('.notifications-toasts').allTextContents());
            throw error;
        }
        const point = async (n, offset = 2) => {
            const bounds = await line(n).boundingBox();
            assert(bounds, 'Expected a visible line at ' + n);
            return { x: bounds.x + offset, y: bounds.y + bounds.height / 2 };
        };
        const touch = (type, ...touchPoints) => cdp.send('Input.dispatchTouchEvent', { type, touchPoints });
        const hold = (ms = 470) => new Promise(resolve => setTimeout(resolve, ms));
        const save = () => page.evaluate(() => window.mobileCommand('workbench.action.files.save'));
        const menu = page.getByRole('group', { name: 'Text editing' });
        const input = page.locator('.part.editor textarea.inputarea');

        // Reproduce a keyboard-pan coordinate mismatch and an unusable WebKit
        // caret result. The DOM stays in place so the expected positions are known.
        await page.evaluate(() => {
            const pan = { X: 18, Y: 84 };
            const root = document.documentElement;
            const original = root.getBoundingClientRect.bind(root);
            root.getBoundingClientRect = () => {
                const bounds = original();
                return new DOMRect(bounds.x - pan.X, bounds.y - pan.Y, bounds.width, bounds.height);
            };
            for (const axis of ['X', 'Y']) {
                for (const prefix of ['client', 'page']) {
                    const property = prefix + axis;
                    const touchGetter = Object.getOwnPropertyDescriptor(Touch.prototype, property).get;
                    const pointerGetter = Object.getOwnPropertyDescriptor(MouseEvent.prototype, property).get;
                    Object.defineProperty(Touch.prototype, property, {
                        get() { return touchGetter.call(this) + pan[axis]; }
                    });
                    Object.defineProperty(PointerEvent.prototype, property, {
                        get() { return pointerGetter.call(this) + (this.pointerType === 'touch' ? pan[axis] : 0); }
                    });
                }
            }
            document.caretRangeFromPoint = () => null;
        });

        await input.evaluate(element => element.blur());
        const columnSix = await line(2).evaluate(element => {
            const text = document.createTreeWalker(element, NodeFilter.SHOW_TEXT).nextNode();
            const range = document.createRange();
            range.setStart(text, 5);
            range.collapse(true);
            const rect = range.getBoundingClientRect();
            return { x: rect.x, y: rect.y + rect.height / 2 };
        });
        await page.touchscreen.tap(columnSix.x, columnSix.y);
        assert(await input.evaluate(element => element === document.activeElement));
        await page.keyboard.insertText('START');
        await save();
        assert(file.includes('\nLine START2 here\n'), 'Tap and type should insert at the tapped line and column.');
        await page.keyboard.press('Meta+z');
        await save();
        assert.equal(file, original);

        await touch('touchStart', await point(1));
        await hold();
        await touch('touchMove', await point(3, 43));
        await touch('touchEnd');
        const endHandle = page.getByRole('button', { name: 'Adjust selection end' });
        const handle = await endHandle.boundingBox();
        assert(handle, 'A multiline selection should expose its end handle.');
        const grip = { x: handle.x + handle.width / 2, y: handle.y + handle.height / 2 };
        const lineHeight = (await point(4)).y - (await point(3)).y;
        await touch('touchStart', grip);
        await touch('touchMove', { x: grip.x, y: grip.y + lineHeight });
        await touch('touchEnd');
        await menu.getByRole('button', { name: 'Copy' }).tap();
        assert(clipboard.startsWith('Line 1 here\nLine 2 here\nLine 3 here\nLine '),
            'Dragging the handle should extend the copied Monaco selection. Copied ' + JSON.stringify(clipboard));

        clipboard = 'PASTED';
        await touch('touchStart', await point(2, 20));
        await hold();
        await touch('touchEnd');
        await menu.getByRole('button', { name: 'Paste' }).tap();
        await save();
        assert(file.includes('PASTED'), 'The touch menu should paste into the Code - OSS model.');
        await touch('touchStart', await point(1));
        await hold();
        await touch('touchEnd');
        await menu.getByRole('button', { name: 'Undo' }).tap();
        await save();
        assert.equal(file, original);

        const startOfLine = await input.evaluate(element => {
            const index = element.value.indexOf('Line 5 here');
            if (index >= 0) { element.setSelectionRange(index, index); }
            return index;
        });
        assert(startOfLine >= 0, 'The keyboard input should contain neighboring lines.');
        await page.waitForTimeout(100);
        await page.keyboard.insertText('TRACKPAD');
        await save();
        assert(file.includes('\nTRACKPADLine 5 here\n'), 'Moving the keyboard selection should also move the Code - OSS caret.');

        const viewport = page.viewportSize();
        await page.setViewportSize({ width: viewport.width, height: viewport.height - 265 });
        const scrollStart = await point(12);
        await touch('touchStart', scrollStart);
        for (let delta = 15; delta <= 225; delta += 15) {
            await touch('touchMove', { x: scrollStart.x, y: scrollStart.y - delta });
        }
        await touch('touchEnd');
        await page.waitForFunction(() => document.querySelector('.part.editor .monaco-editor textarea.inputarea') === document.activeElement &&
            Number.parseFloat(document.querySelector('.part.editor .lines-content').style.top) < 0);
        console.log('Code - OSS tap at an exact column, multiline handle drag, copy, paste, undo, and focused scroll passed with offset touch coordinates and browser caret hit testing disabled.');

        await page.setViewportSize(viewport);
        await page.evaluate(() => window.mobileCommand('mobile.terminal'));
        const terminal = page.locator('.xterm');
        await terminal.getByText('Linux fixture ready').waitFor({ timeout: 10000 });
        assert(terminalSize.every(value => value > 0));
        const initialDimensions = terminalSize;
        await terminal.locator('textarea').focus();
        terminalOutput = Array.from({ length: 60 }, (_, i) => 'Terminal output ' + (i + 1)).join('\r\n');
        const lastOutput = terminal.getByText('Terminal output 60', { exact: true });
        await lastOutput.waitFor({ timeout: 10000 });
        const screen = await terminal.locator('.xterm-screen').boundingBox();
        assert(screen, 'Expected a visible terminal screen.');
        const swipe = async (from, to) => {
            const x = screen.x + screen.width * 0.5;
            const start = screen.y + screen.height * from;
            const distance = screen.height * (to - from);
            await touch('touchStart', { x, y: start });
            for (let step = 1; step <= 8; step++) {
                await touch('touchMove', { x, y: start + distance * step / 8 });
            }
            await touch('touchEnd');
        };
        await swipe(0.17, 0.83);
        await lastOutput.waitFor({ state: 'hidden', timeout: 5000 });
        await swipe(0.83, 0.17);
        await lastOutput.waitFor({ timeout: 5000 });
        assert(await terminal.locator('textarea').evaluate(element => element === document.activeElement));
        const terminalKeys = terminal.getByRole('group', { name: 'Terminal keys' });
        for (const name of ['Up Arrow', 'Down Arrow', 'Escape', 'Tab', 'Interrupt (Ctrl+C)', 'Left Arrow', 'Right Arrow']) {
            await terminalKeys.getByRole('button', { name, exact: true }).tap();
        }
        terminalOutput = '\x1b[?1h';
        await page.waitForFunction(() => document.querySelector('.terminal-wrapper').xterm.modes.applicationCursorKeysMode);
        await terminalKeys.getByRole('button', { name: 'Up Arrow' }).tap();
        const cursor = await terminalKeys.getByRole('group', { name: 'Cursor keys' }).boundingBox();
        assert(cursor, 'Expected a draggable cursor control.');
        const cursorPoint = { x: cursor.x + cursor.width / 2, y: cursor.y + cursor.height / 2 };
        await touch('touchStart', cursorPoint);
        await touch('touchMove', { ...cursorPoint, x: cursorPoint.x - 26 });
        await touch('touchMove', { ...cursorPoint, x: cursorPoint.x + 14 });
        await touch('touchEnd');
        assert(await terminal.locator('textarea').evaluate(element => element === document.activeElement));
        await page.keyboard.insertText('echo probe');
        await page.keyboard.press('Enter');
        await page.setViewportSize({ width: viewport.width + 150, height: viewport.height });
        const poll = async (predicate, message) => {
            for (let i = 0; i < 100 && !predicate(); i++) { await hold(30); }
            assert(predicate(), message?.());
        };
        await poll(() => terminalInput === '\x1b[A\x1b[B\x1b\t\x03\x1b[D\x1b[C\x1bOA\x1bOD\x1bOD\x1bOC\x1bOC\x1bOCecho probe\r',
            () => 'Unexpected terminal input: ' + JSON.stringify(terminalInput));
        await poll(() => terminalSize[0] > initialDimensions[0]);
        terminalExit = 0;
        await poll(() => terminalID === undefined);
        console.log('Code - OSS terminal kept keyboard focus through scrollback, key taps, and cursor drags, then resized and closed on shell exit.');
    } finally {
        await browser.close();
    }
}

verify().catch(error => { console.error(error); process.exitCode = 1; }).finally(() => server.close());
