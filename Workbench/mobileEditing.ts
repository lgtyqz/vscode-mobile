import { addDisposableListener } from '../../base/browser/dom.js';
import { DisposableStore } from '../../base/common/lifecycle.js';
import { clientPointFromPage } from '../../editor/browser/controller/touchCoordinates.js';
import { getCodeEditor, ICodeEditor } from '../../editor/browser/editorBrowser.js';
import { ICodeEditorService } from '../../editor/browser/services/codeEditorService.js';
import { EditorOption } from '../../editor/common/config/editorOptions.js';
import { Position } from '../../editor/common/core/position.js';
import { Selection } from '../../editor/common/core/selection.js';
import { Handler } from '../../editor/common/editorCommon.js';
import { ILanguageFeaturesService } from '../../editor/common/services/languageFeatures.js';
import { ICommandService } from '../../platform/commands/common/commands.js';
import { IEditorService } from '../services/editor/common/editorService.js';

export function installMobileEditing(
	editors: IEditorService,
	codeEditors: ICodeEditorService,
	languages: ILanguageFeaturesService,
	commands: ICommandService,
	readClipboard: () => Promise<string>,
	writeClipboard: (text: string) => Promise<void>,
	reportError: (error: unknown) => void
) {
	const disposables = new DisposableStore();
	const editorListeners = disposables.add(new DisposableStore());
	const controls = document.createElement('div');
	controls.className = 'mobile-editor-controls';
	const menu = document.createElement('div');
	menu.className = 'mobile-editor-menu';
	menu.setAttribute('role', 'group');
	menu.setAttribute('aria-label', 'Text editing');
	controls.append(menu);
	controls.hidden = true;
	document.body.append(controls);
	disposables.add({ dispose: () => controls.remove() });

	let editor: ICodeEditor | undefined;
	let activeHandle: HTMLButtonElement | undefined;
	let anchor: Position | undefined;
	let handleOffset = { x: 0, y: 0 };

	function hide() {
		controls.hidden = true;
		editorListeners.clear();
		editor = undefined;
		activeHandle = undefined;
		anchor = undefined;
	}

	function positionOf(position: Position) {
		const visible = editor?.getScrolledVisiblePosition(position);
		const frame = editor?.getDomNode()?.getBoundingClientRect();
		if (!visible || !frame || visible.top + visible.height < 0 || visible.top >= frame.height) { return; }
		return { x: Math.min(frame.right, Math.max(frame.left, frame.left + visible.left)),
			y: frame.top + visible.top, height: visible.height };
	}

	function render() {
		if (!editor) { return; }
		const selection = editor.getSelection();
		const model = editor.getModel();
		if (!selection || !model) { return; }
		copy.disabled = selection.isEmpty();
		paste.hidden = undo.hidden = editor.getOption(EditorOption.readOnly);
		definition.hidden = !languages.definitionProvider.has(model);
		const start = positionOf(selection.getStartPosition());
		const end = positionOf(selection.getEndPosition());
		for (const [handle, point] of [[startHandle, start], [endHandle, end]] as const) {
			handle.hidden = selection.isEmpty() || !point;
			if (point) {
				handle.style.left = point.x + 'px';
				handle.style.top = point.y + point.height + 'px';
			}
		}
		const point = start ?? end;
		menu.hidden = !point;
		if (point) {
			menu.style.left = Math.max(8, Math.min(point.x - menu.offsetWidth / 2, innerWidth - menu.offsetWidth - 8)) + 'px';
			menu.style.top = (point.y >= menu.offsetHeight + 10 ? point.y - menu.offsetHeight - 8 : point.y + point.height + 22) + 'px';
		}
	}

	function button(label: string, run: (editor: ICodeEditor) => void | Promise<void>) {
		const item = document.createElement('button');
		item.type = 'button';
		item.textContent = label;
		menu.append(item);
		disposables.add(addDisposableListener(item, 'click', () => {
			const current = editor;
			if (current) { void Promise.resolve(run(current)).catch(reportError); }
		}));
		return item;
	}

	const copy = button('Copy', async current => {
		const selection = current.getSelection();
		const text = selection && current.getModel()?.getValueInRange(selection);
		if (text) {
			await writeClipboard(text);
			hide();
		}
	});
	const paste = button('Paste', async current => {
		const model = current.getModel();
		const selection = current.getSelection();
		const text = await readClipboard();
		const latest = current.getSelection();
		if (editor === current && model === current.getModel() && latest && selection?.equalsSelection(latest) && text) {
			current.trigger('mobile', Handler.Paste, { text });
			hide();
		}
	});
	const undo = button('Undo', current => {
		current.trigger('mobile', 'undo', null);
		hide();
	});
	button('Select All', current => {
		const range = current.getModel()?.getFullModelRange();
		if (range) { current.setSelection(range); }
	});
	const definition = button('Definition', async current => {
		const selection = current.getSelection();
		if (selection && !selection.isEmpty()) { current.setPosition(selection.getStartPosition()); }
		hide();
		current.focus();
		await commands.executeCommand('editor.action.revealDefinition');
	});
	definition.setAttribute('aria-label', 'Go to Definition');

	function pointerPoint(event: PointerEvent) {
		return event.pointerType === 'touch' ? clientPointFromPage(event, document) : { x: event.clientX, y: event.clientY };
	}

	function handle(label: string, start: boolean) {
		const element = document.createElement('button');
		element.type = 'button';
		element.className = 'mobile-editor-handle';
		element.setAttribute('aria-label', label);
		controls.append(element);
		disposables.add(addDisposableListener(element, 'pointerdown', (event: PointerEvent) => {
			const selection = editor?.getSelection();
			if (!selection) { return; }
			const point = positionOf(start ? selection.getStartPosition() : selection.getEndPosition());
			if (!point) { return; }
			activeHandle = element;
			anchor = start ? selection.getEndPosition() : selection.getStartPosition();
			const finger = pointerPoint(event);
			handleOffset = { x: finger.x - point.x, y: finger.y - point.y - point.height / 2 };
			element.setPointerCapture(event.pointerId);
		}));
		disposables.add(addDisposableListener(element, 'pointermove', (event: PointerEvent) => {
			if (activeHandle !== element || !anchor || !editor) { return; }
			// The captured pointer can be over the handle or menu. Hit-test the text beneath them.
			controls.style.pointerEvents = 'none';
			try {
				const finger = pointerPoint(event);
				const target = editor.getTargetAtClientPoint(finger.x - handleOffset.x, finger.y - handleOffset.y);
				if (target?.position) { editor.setSelection(Selection.fromPositions(anchor, target.position)); }
			} finally {
				controls.style.pointerEvents = '';
			}
		}));
		disposables.add(addDisposableListener(element, 'lostpointercapture', () => {
			activeHandle = undefined;
			anchor = undefined;
		}));
		return element;
	}
	const startHandle = handle('Adjust selection start', true);
	const endHandle = handle('Adjust selection end', false);

	disposables.add(addDisposableListener(controls, 'pointerdown', event => event.preventDefault()));
	disposables.add(addDisposableListener(document, 'pointerdown', event => {
		if (event.target instanceof Node && !controls.contains(event.target)) { hide(); }
	}, true));
	disposables.add(addDisposableListener(document, 'iphone-editor-touch-menu', event => {
		const target = event.target;
		if (!(target instanceof Node)) { return; }
		const active = getCodeEditor(editors.activeTextEditorControl);
		const current = active?.getDomNode()?.contains(target) ? active :
			codeEditors.listCodeEditors().find(candidate => candidate.getDomNode()?.contains(target));
		if (!current) { return; }
		hide();
		editor = current;
		controls.hidden = false;
		editorListeners.add(current.onDidChangeCursorSelection(render));
		editorListeners.add(current.onDidScrollChange(render));
		editorListeners.add(current.onDidLayoutChange(render));
		editorListeners.add(current.onDidChangeModel(hide));
		editorListeners.add(current.onDidDispose(hide));
		render();
	}));
	disposables.add(editors.onDidActiveEditorChange(hide));
	return disposables;
}
