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


shutil.copyfile(root / "Workbench/mobileWorkspace.ts", upstream / "src/vs/workbench/browser/mobileWorkspace.ts")
shutil.copyfile(root / "Workbench/start.ts", upstream / "src/vs/code/browser/workbench/workbench.ts")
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
replace(
    "src/vs/workbench/browser/web.main.ts",
    "const instantiationService = accessor.get(IInstantiationService);",
    "const instantiationService = accessor.get(IInstantiationService);\n"
    "\t\t\tfor (const provider of registerIPhoneSearch(instantiationService)) { this._register(provider); }",
)
# Quick input is already onscreen. Focusing it should only open the keyboard.
replace("src/vs/platform/quickinput/browser/quickInputBox.ts",
        "this.findInput.focus();", "this.findInput.inputBox.inputElement.focus({ preventScroll: true });")
controller = "src/vs/editor/browser/controller/"
shutil.copyfile(root / "Workbench/touchSelection.ts", upstream / (controller + "touchSelection.ts"))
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
replace(pointer, pointer_start,
        "this._lastPointerType = 'mouse';\n"
        "\t\tif (platform.isIOS) {\n"
        "\t\t\tthis._register(installTouchSelection(this.viewHelper.linesContentDomNode, (x, y, extend) => {\n"
        "\t\t\t\tconst target = this.getTargetAtClientPoint(x, y);\n"
        "\t\t\t\tif (target?.position) {\n"
        "\t\t\t\t\tif (!extend) { this.viewHelper.focusTextArea(); }\n"
        "\t\t\t\t\tthis._dispatchGestureTarget(target, 1, extend);\n"
        "\t\t\t\t}\n"
        "\t\t\t}));\n\t\t}\n\n")
replace(pointer, "false);\n\t\tif (target.position) {\n\t\t\tthis.viewController.dispatchMouse",
        "false);\n\t\tthis._dispatchGestureTarget(target, event.tapCount, inSelectionMode);\n\t}\n\n"
        "\tprivate _dispatchGestureTarget(target: IMouseTarget, tapCount: number, inSelectionMode: boolean): void {\n"
        "\t\tif (target.position) {\n\t\t\tthis.viewController.dispatchMouse")
replace(pointer, "mouseDownCount: event.tapCount,", "mouseDownCount: tapCount,")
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
product_file.write_text(json.dumps(product, indent=2) + "\n")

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
