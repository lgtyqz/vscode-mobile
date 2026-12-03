"""Apply the mobile embedder to a dedicated Code - OSS checkout."""
import json
from pathlib import Path
import shutil
import sys

root, upstream = map(Path, sys.argv[1:])


def replace(path, old, new):
    file = upstream / path
    source = file.read_text()
    if new in source:
        return
    if source.count(old) != 1:
        raise SystemExit(f"Expected one patch location in {file}")
    file.write_text(source.replace(old, new))


for name in ("mobileWorkspace.ts", "mobileEditing.ts", "mobileDefinitions.ts", "mobileTerminal.ts", "mobileTerminalScroll.ts", "mobileTerminalKeys.ts"):
    shutil.copyfile(root / "Workbench" / name, upstream / "src/vs/workbench/browser" / name)
shutil.copyfile(root / "Workbench/start.ts", upstream / "src/vs/code/browser/workbench/workbench.ts")
embedder = "src/vs/workbench/services/terminal/common/embedderTerminalService.ts"
replace(embedder, "\topen(): void;", "\topen(columns: number, rows: number): void;")
replace(embedder, "\t//   handleInput?(data: string): void;\n\t//   setDimensions?(dimensions: TerminalDimensions): void;",
        "\thandleInput?(data: string): void;\n\tsetDimensions?(columns: number, rows: number): void;")
replace(embedder, "new EmbedderTerminalProcess(terminalId, options.pty)",
        "new EmbedderTerminalProcess(terminalId, options.pty, cols, rows)")
replace(embedder, "pty: IEmbedderTerminalPty\n\t)", "pty: IEmbedderTerminalPty,\n\t\tprivate readonly _cols: number,\n\t\tprivate readonly _rows: number\n\t)")
replace(embedder, "this._pty.open();", "this._pty.open(this._cols, this._rows);")
replace(embedder, "input(): void {\n\t\t// not supported\n\t}",
        "input(data: string): void {\n\t\tthis._pty.handleInput?.(data);\n\t}")
replace(embedder, "resize(): void {\n\t\t// no-op\n\t}",
        "resize(columns: number, rows: number): void {\n\t\tthis._pty.setDimensions?.(columns, rows);\n\t}")
xterm = "src/vs/workbench/contrib/terminal/browser/xterm/xtermTerminal.ts"
replace(xterm, "import * as dom from",
        "import { installTerminalTouchScroll } from '../../../../browser/mobileTerminalScroll.js';\nimport * as dom from")
terminal_screen = """const screen = container.querySelector<HTMLElement>('.xterm-screen')!;
		if (screen.ownerDocument.body.classList.contains('mobile-workspace')) {
			ad.add(installTerminalTouchScroll(screen, this.raw));
		}
		return screen;"""
old_terminal_screen = (terminal_screen if terminal_screen in (upstream / xterm).read_text()
                       else "return this._attached?.container.querySelector('.xterm-screen')!;")
replace(xterm, old_terminal_screen, terminal_screen.replace(
    "ad.add(installTerminalTouchScroll(screen, this.raw));",
    "ad.add(installTerminalTouchScroll(screen, this.raw));\n\t\t\tad.add(installTerminalKeys(this.raw.element, this.raw));"))
replace(xterm, "import { installTerminalTouchScroll } from",
        "import { installTerminalKeys } from '../../../../browser/mobileTerminalKeys.js';\nimport { installTerminalTouchScroll } from")
replace(
    "src/vs/workbench/browser/web.main.ts",
    "import { IInstantiationService, ServicesAccessor }",
    "import { IPhoneFiles, registerIPhoneSearch } from './mobileWorkspace.js';\n"
    "import { IInstantiationService, ServicesAccessor }",
)
replace(
    "src/vs/workbench/browser/web.main.ts",
    "await this.registerIndexedDBFileSystemProviders(environmentService, fileService, logService, loggerService, logsPath);",
    "await this.registerIndexedDBFileSystemProviders(environmentService, fileService, logService, loggerService, logsPath);\n"
    "\t\tthis._register(fileService.registerProvider('iphone', this._register(new IPhoneFiles())));",
)
replace("src/vs/workbench/browser/web.main.ts",
        "import { IInstantiationService, ServicesAccessor } from '../../platform/instantiation/common/instantiation.js';",
        "import { IInstantiationService, ServicesAccessor } from '../../platform/instantiation/common/instantiation.js';\n"
        "import { IPhoneCommittedFiles } from './mobileWorkspace.js';")
replace("src/vs/workbench/browser/web.main.ts",
        "this._register(fileService.registerProvider('iphone', this._register(new IPhoneFiles())));",
        "this._register(fileService.registerProvider('iphone', this._register(new IPhoneFiles())));\n"
        "\t\tthis._register(fileService.registerProvider('iphone-head', new IPhoneCommittedFiles()));")
replace(
    "src/vs/workbench/browser/web.main.ts",
    "const instantiationService = accessor.get(IInstantiationService);",
    "const instantiationService = accessor.get(IInstantiationService);\n"
    "\t\t\tfor (const provider of registerIPhoneSearch(instantiationService)) { this._register(provider); }",
)
# Quick input is already onscreen. Focusing it should only open the keyboard.
replace("src/vs/platform/quickinput/browser/quickInputBox.ts",
        "this.findInput.focus();", "this.findInput.inputBox.inputElement.focus({ preventScroll: true });")
replace("src/vs/base/browser/ui/inputbox/inputBox.ts",
        "public focus(): void {\n\t\tthis.input.focus();\n\t}",
        "public focus(): void {\n\t\tthis.input.focus({ preventScroll: !!this.input.closest('.search-view') });\n\t}")
definition_gesture = "src/vs/editor/contrib/gotoSymbol/browser/link/clickLinkGesture.ts"
replace(definition_gesture, "if (platform.isMacintosh) {\n\t\t\treturn new ClickLinkOptions(KeyCode.Meta",
        "if (platform.isMacintosh || platform.isIOS) {\n\t\t\treturn new ClickLinkOptions(KeyCode.Meta")
replace(definition_gesture, "if (platform.isMacintosh) {\n\t\treturn new ClickLinkOptions(KeyCode.Alt",
        "if (platform.isMacintosh || platform.isIOS) {\n\t\treturn new ClickLinkOptions(KeyCode.Alt")
controller = "src/vs/editor/browser/controller/"
for name in ("touchSelection.ts", "touchCoordinates.ts"):
    shutil.copyfile(root / "Workbench" / name, upstream / controller / name)
mouse = controller + "mouseHandler.ts"
replace(mouse, "import { HitTestContext", "import { renderedTouchPosition } from './touchCoordinates.js';\nimport { HitTestContext")
replace(mouse, "return this.mouseTargetFactory.createMouseTarget(this.viewHelper.getLastRenderData(), editorPos, pos, relativePos, null);",
        "if (this.viewHelper.viewDomNode.ownerDocument.body.classList.contains('mobile-workspace')) {\n"
        "\t\t\tconst position = renderedTouchPosition(this._context, this.viewHelper, relativePos);\n"
        "\t\t\tif (position) {\n"
        "\t\t\t\tconst injectedText = this._context.viewModel.getInjectedTextAt(position);\n"
        "\t\t\t\treturn MouseTarget.createContentText(null, position.column, position, null, { injectedText, mightBeForeignElement: false });\n"
        "\t\t\t}\n"
        "\t\t}\n"
        "\t\treturn this.mouseTargetFactory.createMouseTarget(this.viewHelper.getLastRenderData(), editorPos, pos, relativePos, null);")
replace(controller + "pointerHandler.ts", "import { BrowserFeatures }",
        "import { installTouchSelection } from './touchSelection.js';\nimport { BrowserFeatures }")
pointer = controller + "pointerHandler.ts"
pointer_start = "this._lastPointerType = 'mouse';\n\n"
previous_touch_handler = (
    "this._lastPointerType = 'mouse';\n"
    "\t\tif (platform.isIOS) {\n"
    "\t\t\tthis._register(installTouchSelection(this.viewHelper.linesContentDomNode, (event, extend) => {\n"
    "\t\t\t\tif (!extend) { this.viewHelper.focusTextArea(); }\n"
    "\t\t\t\tevent.tapCount = 1;\n"
    "\t\t\t\tthis._dispatchGesture(event, extend);\n"
    "\t\t\t}));\n\t\t}\n\n"
)
if previous_touch_handler in (upstream / pointer).read_text():
    replace(pointer, previous_touch_handler, pointer_start)
current_touch_handler = (
    "this._lastPointerType = 'mouse';\n"
    "\t\tif (platform.isIOS) {\n"
    "\t\t\tthis._register(installTouchSelection(this.viewHelper.linesContentDomNode, (x, y, extend) => {\n"
    "\t\t\t\tconst target = this.getTargetAtClientPoint(x, y);\n"
    "\t\t\t\tif (target?.position) {\n"
    "\t\t\t\t\tif (!extend) { this.viewHelper.focusTextArea(); }\n"
    "\t\t\t\t\tthis._dispatchGestureTarget(target, 1, extend);\n"
    "\t\t\t\t}\n"
    "\t\t\t}));\n\t\t}\n\n"
)
if current_touch_handler in (upstream / pointer).read_text():
    replace(pointer, current_touch_handler, pointer_start)
replace(pointer, pointer_start,
        "this._lastPointerType = 'mouse';\n"
        "\t\tif (document.body.classList.contains('mobile-workspace')) {\n"
        "\t\t\tthis._register(installTouchSelection(this.viewHelper.linesContentDomNode, (x, y, count, extend) => {\n"
        "\t\t\t\tconst target = this.getTargetAtClientPoint(x, y);\n"
        "\t\t\t\tif (target?.position) { this._dispatchGestureTarget(target, count, extend); }\n"
        "\t\t\t}, () => this.viewHelper.focusTextArea()));\n\t\t}\n\n")
replace(pointer,
        "const isPhone = platform.isIOS || (platform.isAndroid && platform.isMobile);",
        "const isPhone = platform.isIOS || (platform.isAndroid && platform.isMobile) || document.body.classList.contains('mobile-workspace');")
replace(pointer, "false);\n\t\tif (target.position) {\n\t\t\tthis.viewController.dispatchMouse",
        "false);\n\t\tthis._dispatchGestureTarget(target, event.tapCount, inSelectionMode);\n\t}\n\n"
        "\tprivate _dispatchGestureTarget(target: IMouseTarget, tapCount: number, inSelectionMode: boolean): void {\n"
        "\t\tif (target.position) {\n\t\t\tthis.viewController.dispatchMouse")
replace(pointer, "mouseDownCount: event.tapCount,", "mouseDownCount: tapCount,")
replace(pointer,
        "this.viewHelper.focusTextArea();\n\t\tthis._dispatchGesture(event, /*inSelectionMode*/false);",
        "this._dispatchGesture(event, /*inSelectionMode*/false);\n\t\tthis.viewHelper.focusTextArea();")
# Give the iOS keyboard surrounding lines and forward native selection handles
# and spacebar-trackpad movements through Monaco's offset-to-model mapping.
textarea = "src/vs/editor/browser/controller/editContext/textArea/"
replace(textarea + "textAreaEditContext.ts",
        "if (this._accessibilitySupport === AccessibilitySupport.Disabled) {\n\t\t\t\t\t// We know",
        "if (!platform.isIOS && this._accessibilitySupport === AccessibilitySupport.Disabled) {\n\t\t\t\t\t// We know")
replace(textarea + "textAreaEditContext.ts",
        "if (platform.isMacintosh || this._accessibilitySupport === AccessibilitySupport.Enabled)",
        "if (platform.isIOS || platform.isMacintosh || this._accessibilitySupport === AccessibilitySupport.Enabled)")
replace(textarea + "textAreaEditContextInput.ts",
        "import { OperatingSystem }", "import { isIOS, OperatingSystem }")
replace(textarea + "textAreaEditContextInput.ts",
        "if (!this._browser.isChrome) {", "if (!this._browser.isChrome && !isIOS) {")
# A real drag can immediately follow a render. The existing value and selection
# comparisons discard programmatic writes without swallowing the next movement.
replace(textarea + "textAreaEditContextInput.ts", "if (delta1 < 5) {", "if (!isIOS && delta1 < 5) {")
replace(textarea + "textAreaEditContextInput.ts", "if (delta2 < 100) {", "if (!isIOS && delta2 < 100) {")
# Native text controls can deliver selection events on the element itself.
native_input = textarea + "textAreaEditContextInput.ts"
replace(native_input, "readonly ownerDocument: Document;",
        "readonly ownerDocument: Document;\n\treadonly onNativeSelectionChange?: Event<unknown>;")
replace(native_input, "public get ownerDocument(): Document {",
        "public readonly onNativeSelectionChange = Event.any(\n"
        "\t\tthis._register(new DomEmitter(this._actual, 'selectionchange')).event,\n"
        "\t\tthis._register(new DomEmitter(this._actual, 'select')).event\n"
        "\t);\n\n\tpublic get ownerDocument(): Document {")
replace(native_input, "return dom.addDisposableListener(this._textArea.ownerDocument, 'selectionchange', (e) => {//todo",
        "const onSelectionChange = () => {")
replace(native_input, "this._onSelectionChangeRequest.fire(newSelection);\n\t\t});",
        "this._onSelectionChangeRequest.fire(newSelection);\n\t\t};\n"
        "\t\tconst listeners = new DisposableStore();\n"
        "\t\tlisteners.add(dom.addDisposableListener(this._textArea.ownerDocument, 'selectionchange', onSelectionChange));\n"
        "\t\tif (isIOS && this._textArea.onNativeSelectionChange) {\n"
        "\t\t\tlisteners.add(this._textArea.onNativeSelectionChange(onSelectionChange));\n"
        "\t\t\t// Older WebKit can update the trackpad caret without notifying the page.\n"
        "\t\t\tconst window = this._textArea.ownerDocument.defaultView;\n"
        "\t\t\tif (window) {\n"
        "\t\t\t\tconst timer = window.setInterval(onSelectionChange, 50);\n"
        "\t\t\t\tlisteners.add(toDisposable(() => window.clearInterval(timer)));\n"
        "\t\t\t}\n"
        "\t\t}\n\t\treturn listeners;")
replace(native_input, "import { Disposable, IDisposable, MutableDisposable }",
        "import { Disposable, DisposableStore, IDisposable, MutableDisposable, toDisposable }")
replace(native_input, "const onSelectionChange = () => {\n\t\t\tinputLatency.onSelectionChange();",
        "const onSelectionChange = () => {")
replace(native_input, "const _newSelectionStartPosition =",
        "inputLatency.onSelectionChange();\n\t\t\tconst _newSelectionStartPosition =")
# Compare against the offsets actually present after a write. WebKit can
# preserve a backward selection even when the bounds match a sorted Range.
replace(native_input, "private _selectionChangeListener: IDisposable | null;",
        "private _selectionChangeListener: IDisposable | null;\n"
        "\tprivate _lastNativeSelection?: [number, number];")
replace(native_input, "if (this._textAreaState.selectionStart === newSelectionStart && this._textAreaState.selectionEnd === newSelectionEnd) {",
        "const [previousStart, previousEnd] = this._lastNativeSelection ?? [this._textAreaState.selectionStart, this._textAreaState.selectionEnd];\n"
        "\t\t\tif (previousStart === newSelectionStart && previousEnd === newSelectionEnd) {")
replace(native_input, "inputLatency.onSelectionChange();\n\t\t\tconst _newSelectionStartPosition =",
        "if (isIOS) { this._lastNativeSelection = [newSelectionStart, newSelectionEnd]; }\n"
        "\t\t\tinputLatency.onSelectionChange();\n\t\t\tconst _newSelectionStartPosition =")
replace(native_input, "textAreaState.writeToTextArea(reason, this._textArea, this._hasFocus);",
        "textAreaState.writeToTextArea(reason, this._textArea, this._hasFocus);\n"
        "\t\tif (isIOS) { this._lastNativeSelection = [this._textArea.getSelectionStart(), this._textArea.getSelectionEnd()]; }")
replace(native_input, "hasFocus(): boolean;",
        "hasFocus(): boolean;\n\tfocusForKeyboard?(): void;")
replace(native_input, "public hasFocus(): boolean {",
        "public focusForKeyboard(): void {\n\t\tthis._actual.focus({ preventScroll: true });\n\t}\n\n"
        "\tpublic hasFocus(): boolean {")
replace(native_input, "public focusTextArea(): void {\n",
        "public focusTextArea(): void {\n"
        "\t\tif (isIOS) { this._textArea.focusForKeyboard?.(); }\n")
replace(native_input, "const typeInput = TextAreaState.deduceInput(this._textAreaState, newState, /*couldBeEmojiInput*/this._OS === OperatingSystem.Macintosh);",
        "const typeInput = TextAreaState.deduceInput(this._textAreaState, newState, /*couldBeEmojiInput*/this._OS === OperatingSystem.Macintosh);\n"
        "\t\t\tif (isIOS && (e.inputType === 'insertText' || e.inputType === 'insertReplacementText')) {\n"
        "\t\t\t\ttypeInput.text = typeInput.text.replace(/[“”]/g, '\"').replace(/[‘’]/g, \"'\");\n"
        "\t\t\t}")
# The native cursor needs complete neighbouring lines even with accessibility disabled.
replace(textarea + "textAreaEditContext.ts",
        "wrappingColumn !== -1 && this._accessibilitySupport !== AccessibilitySupport.Disabled",
        "wrappingColumn !== -1 && (platform.isIOS || this._accessibilitySupport !== AccessibilitySupport.Disabled)")
replace(textarea + "textAreaEditContext.ts",
        "this._textAreaWidth = (canUseZeroSizeTextarea ? 0 : 1);",
        "this._textAreaWidth = platform.isIOS ? layoutInfo.contentWidth : (canUseZeroSizeTextarea ? 0 : 1);")
replace(textarea + "textAreaEditContext.ts",
        "this._viewController.setSelection(modelSelection);",
        "this._viewController.setSelection(modelSelection);\n"
        "\t\t\tif (platform.isIOS) { this._context.viewModel.revealPrimaryCursor('keyboard', true, true); }")
# Give UIKit a real multiline hit area around the caret. A one-row textarea
# clips the native selection handles and the spacebar trackpad's vertical range.
replace(textarea + "textAreaEditContext.ts", "import { FastDomNode, createFastDomNode }",
        "import { Gesture } from '../../../../../base/browser/touch.js';\nimport { FastDomNode, createFastDomNode }")
replace(textarea + "textAreaEditContext.ts", "PartFingerprints.write(this.textArea, PartFingerprint.TextArea);",
        "PartFingerprints.write(this.textArea, PartFingerprint.TextArea);\n"
        "\t\tif (platform.isIOS) { this._register(Gesture.ignoreTarget(this.textArea.domNode)); }")
render_anchor = "// The primary cursor is in the viewport (at least vertically) => place textarea on the cursor"
replace(textarea + "textAreaEditContext.ts", render_anchor, """if (platform.isIOS) {
			const input = this.textArea.domNode;
			const state = this._textAreaInput.textAreaState;
			const selection = this._selections[0];
			const before = (state.newlineCountBeforeSelection ?? newlinecount(input.value.slice(0, input.selectionStart)))
				+ selection.positionLineNumber - selection.startLineNumber;
			const above = Math.min(before, 3) * this._lineHeight;
			const boxTop = Math.max(0, top - above);
			const height = Math.min(this._contentHeight - boxTop, top - boxTop + 4 * this._lineHeight);
			this._doRender({
				lastRenderPosition: this._primaryCursorPosition,
				top: boxTop, left: this._contentLeft, width: this._contentWidth, height,
				useCover: false
			});
			input.scrollTop = Math.max(0, before * this._lineHeight - (top - boxTop));
			input.scrollLeft = this._scrollLeft;
			return;
		}

		""" + render_anchor)
# Adjacent context lets the keyboard move back across the start of a page.
reader = controller + "editContext/screenReaderUtils.ts"
replace(reader, "import { EndOfLinePreference }",
        "import { isIOS } from '../../../../base/common/platform.js';\nimport { EndOfLinePreference }")
replace(reader, "const LIMIT_CHARS = 500;", "const LIMIT_CHARS = isIOS ? 8192 : 500;")
replace(reader, "let pretextRange = selectionStartPageRange.intersectRanges",
        "const before = isIOS ? selectionStartPageRange.setStartPosition(Math.max(1, selectionStartPageRange.startLineNumber - 1), 1) : selectionStartPageRange;\n"
        "\t\tlet pretextRange = before.intersectRanges")
replace(reader, "let posttextRange = selectionEndPageRange.intersectRanges",
        "const after = isIOS ? selectionEndPageRange.setEndPosition(selectionEndPageRange.endLineNumber + 1, 1) : selectionEndPageRange;\n"
        "\t\tlet posttextRange = after.intersectRanges")
replace(
    "build/gulpfile.vscode.web.js",
    "const minifyVSCodeWebTask =",
    "gulp.task(bundleVSCodeWebTask);\n\nconst minifyVSCodeWebTask =",
)
replace(
    "build/gulpfile.vscode.web.js",
    "entryPoints: vscodeWebEntryPoints,",
    "entryPoints: vscodeWebEntryPoints,\n\t\t\t\tskipTSBoilerplateRemoval: () => true,",
)
replace(
    "build/gulpfile.vscode.web.js",
    "buildfile.workbenchWeb,",
    "buildfile.workbenchWeb,\n\tbuildfile.entrypoint('vs/code/browser/workbench/workbench'),",
)
replace("build/lib/optimize.js", "target: ['es2022'],\n                loader:", "target: ['safari16'],\n                loader:")
replace("build/lib/optimize.js", "metafile: true, // enables res.metafile", "metafile: true, // enables res.metafile\n                minify: true,")
replace("build/lib/tsb/transpiler.js", "sourcemap: 'inline',", "sourcemap: false,")
gulpfile = upstream / "gulpfile.js"
task = """
const mobileGulp = require('gulp');
const mobileCompile = require('./build/lib/compilation');
const mobileDate = require('./build/lib/date');
const mobileUtils = require('./build/lib/util');
mobileGulp.task('mobile-transpile', mobileGulp.series(
    mobileUtils.rimraf('out-build'),
    mobileDate.writeISODate('out-build'),
    mobileCompile.transpileTask('src', 'out-build', true)
));
"""
if task not in gulpfile.read_text():
    with gulpfile.open("a") as file:
        file.write(task)
product_file = upstream / "product.json"
product = json.loads(product_file.read_text())
product.update(nameShort="Mobile Workspace", nameLong="Mobile Workspace", builtInExtensions=[])
product.pop("webviewContentExternalBaseUrlTemplate", None)
product["extensionsGallery"] = {
    "serviceUrl": "https://open-vsx.org/vscode/gallery",
    "itemUrl": "https://open-vsx.org/vscode/item",
    "resourceUrlTemplate": "https://open-vsx.org/vscode/unpkg/{publisher}/{name}/{version}/{path}",
    "extensionUrlTemplate": "https://open-vsx.org/vscode/gallery/{publisher}/{name}/latest",
}
product_file.write_text(json.dumps(product, indent=2) + "\n")

# Preserve existing installations when adding a batch of web extensions.
replace(
    "src/vs/workbench/services/extensionManagement/browser/webExtensionsScannerService.ts",
    "webExtensions.some(extension => !areSameExtensions(installedExtension.identifier, extension.identifier))",
    "webExtensions.every(extension => !areSameExtensions(installedExtension.identifier, extension.identifier))",
)

dest = upstream / ".build/web/extensions"
for name in ("theme-defaults", "javascript", "typescript-basics", "json", "html", "css",
             "python", "swift", "markdown-basics", "shellscript", "yaml", "c", "rust", "git-base"):
    source = upstream / "extensions" / name
    if not (source / "package.json").is_file():
        continue
    target = dest / name
    target.mkdir(parents=True, exist_ok=True)
    for child in source.iterdir():
        if child.is_file() and (child.suffix == ".json" or child.name.startswith("LICENSE")):
            shutil.copyfile(child, target / child.name)
        elif child.name in {"syntaxes", "themes", "fileicons", "snippets"} and child.is_dir():
            shutil.copytree(child, target / child.name, dirs_exist_ok=True)
    manifest = target / "package.json"
    data = json.loads(manifest.read_text())
    for key in ("main", "browser", "activationEvents", "extensionDependencies", "extensionPack"):
        data.pop(key, None)
    manifest.write_text(json.dumps(data, indent=2) + "\n")
