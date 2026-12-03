import { URI } from '../../../base/common/uri.js';
import { create, commands, window as workbenchWindow } from '../../../workbench/workbench.web.main.internal.js';
import { iphone } from '../../../workbench/browser/mobileWorkspace.js';
import { MobileTerminal } from '../../../workbench/browser/mobileTerminal.js';

const path = new URL(location.href).searchParams.get('project');
const folder = path ? { folderUri: URI.from({ scheme: 'iphone', path: '/' + path }) } : undefined;
const options = [
	{ id: 'mobile.projects', label: 'Mobile Workspace: Open Project', action: 'projects' },
	{ id: 'mobile.git', label: 'Mobile Workspace: Source Control', action: 'sourceControl' },
	{ id: 'mobile.codex', label: 'Mobile Workspace: Codex', action: 'codex' }
];
create(document.body, {
	workspaceProvider: {
		workspace: folder,
		trusted: true,
		open: async () => { await iphone('projects'); return false; }
	},
	configurationDefaults: {
		'workbench.startupEditor': 'none',
		'workbench.colorTheme': 'Default Dark Modern',
		'workbench.welcomePage.walkthroughs.openOnInstall': false,
		'workbench.activityBar.location': 'hidden',
		'workbench.editor.enablePreview': false,
		'workbench.tips.enabled': false,
		'window.menuBarVisibility': 'hidden',
		'window.commandCenter': false,
		'window.titleBarStyle': 'custom',
		'editor.minimap.enabled': false,
		'editor.fontSize': 16,
		'editor.wordWrap': 'on',
		'editor.glyphMargin': false,
		'editor.links': false,
		'editor.detectIndentation': true,
		'extensions.autoUpdate': false,
		'extensions.autoCheckUpdates': false,
		'telemetry.telemetryLevel': 'off',
		'security.workspace.trust.enabled': false
	},
	commands: [
		...options.map(option => ({ id: option.id, label: option.label, handler: () => iphone(option.action) })),
		{ id: 'mobile.terminal', label: 'Mobile Workspace: Terminal', handler: toggleTerminal }
	]
});

let terminal: MobileTerminal | undefined;
let terminalClosing: Promise<unknown> = Promise.resolve();
async function toggleTerminal(): Promise<void> {
	if (!folder) {
		await workbenchWindow.showInformationMessage('Open a project to start its Linux terminal.');
		return;
	}
	if (terminal) {
		await commands.executeCommand('workbench.action.terminal.toggleTerminal');
		return;
	}
	const session = new MobileTerminal(
		completion => {
			if (terminal === session) {
				terminal = undefined;
				terminalClosing = completion;
			}
		},
		message => { void workbenchWindow.showInformationMessage(message); }
	);
	terminal = session;
	try {
		await terminalClosing;
		await workbenchWindow.createTerminal({ name: 'Alpine Linux', pty: session });
	} catch (error) {
		session.close();
		throw error;
	}
}

interface ReviewFile {
	label: string;
	original?: string;
	modified?: string;
}

const root = globalThis as typeof globalThis & {
	mobileCommand?: (action: string, path?: string) => Promise<unknown>;
	mobileFocusInput?: (search: boolean) => void;
	mobileReview?: (revision: string | null, files: ReviewFile[], all: boolean) => Promise<unknown>;
};
root.mobileReview = (revision, files, all) => {
	const workingFile = (path: string) => URI.from({ scheme: 'iphone', path });
	const committedFile = (path: string, query: string) => URI.from({ scheme: 'iphone-head', path, query });
	const changes = files.map(file => ({
		label: workingFile(file.label),
		original: file.original && revision ? committedFile(file.original, revision) : undefined,
		modified: file.modified ? workingFile(file.modified) : undefined
	}));
	if (all) {
		return commands.executeCommand('_workbench.changes', revision ? 'Working Tree vs HEAD' : 'Working Tree Changes',
			changes.map(({ label, original, modified }) => [label, original, modified]));
	}
	const change = changes[0];
	if (!change) { return Promise.resolve(); }
	const empty = committedFile(change.label.path, 'empty');
	const path = change.label.path.split('/').pop();
	return commands.executeCommand('_workbench.diff', change.original ?? empty, change.modified ?? empty,
		`${path} (${revision ? 'HEAD ↔ Working Tree' : 'New File'})`);
};
let drawer: string | undefined;
root.mobileFocusInput = search => {
	const selector = search ? '.search-view .search-container .monaco-inputbox textarea' :
		'.quick-input-widget .quick-input-filter .monaco-inputbox input';
	const input = document.querySelector<HTMLInputElement | HTMLTextAreaElement>(selector);
	if (input?.getClientRects().length && !input.disabled) {
		input.focus({ preventScroll: true });
	}
};
const closeDrawer = () => {
	drawer = undefined;
	document.querySelector('.monaco-workbench .part.sidebar')?.classList.remove('mobile-sidebar-open');
	return commands.executeCommand('workbench.action.closeSidebar');
};
root.mobileCommand = (action, filePath) => {
	if (action === 'open' && filePath) {
		return commands.executeCommand('vscode.open', URI.from({ scheme: 'iphone', path: filePath }));
	}
	if (action === 'explorer' || action === 'search' || action === 'extensions') {
		if (drawer === action && document.querySelector('.monaco-workbench .part.sidebar.mobile-sidebar-open')) {
			return closeDrawer();
		}
		return commands.executeCommand('workbench.view.' + action).then(result => {
			drawer = action;
			document.querySelector('.monaco-workbench .part.sidebar')?.classList.add('mobile-sidebar-open');
			return result;
		});
	}
	return commands.executeCommand(action);
};
document.addEventListener('pointerdown', event => {
	if (innerWidth > 620 || !(event.target instanceof Element)) { return; }
	if (drawer && event.target.closest('.part.editor')) { void closeDrawer(); }
});
globalThis.addEventListener('iphone-editor-changed', () => {
	if (drawer && innerWidth <= 620) { void closeDrawer(); }
});
void commands.executeCommand('workbench.action.closeSidebar').finally(() => iphone('ready'));
