import { URI } from '../../base/common/uri.js';
import { VSBuffer, decodeBase64, encodeBase64 } from '../../base/common/buffer.js';
import { Emitter, Event } from '../../base/common/event.js';
import { Disposable, IDisposable, toDisposable } from '../../base/common/lifecycle.js';
import { FileChangeType, FileSystemProviderCapabilities, FileSystemProviderErrorCode, FileType, IFileChange, IFileSystemProviderWithFileReadWriteCapability, IStat, createFileSystemProviderError } from '../../platform/files/common/files.js';
import { CancellationToken } from '../../base/common/cancellation.js';
import { ISearchService, SearchProviderType, ISearchResultProvider, IFileQuery, ITextQuery, ISearchComplete, ISearchProgressItem, TextSearchMatch } from '../services/search/common/search.js';
import { IInstantiationService } from '../../platform/instantiation/common/instantiation.js';
import { INotificationService } from '../../platform/notification/common/notification.js';
import { installMobileEditing } from './mobileEditing.js';
import { IEditorService } from '../services/editor/common/editorService.js';
import { ICodeEditorService } from '../../editor/browser/services/codeEditorService.js';
import { ILanguageFeaturesService } from '../../editor/common/services/languageFeatures.js';
import { ICommandService } from '../../platform/commands/common/commands.js';
import { registerLocalDefinitions } from './mobileDefinitions.js';

interface NativeReply<T> {
	value?: T;
	error?: string;
	code?: string;
}

export async function iphone<T>(action: string, args: Record<string, unknown> = {}): Promise<T> {
	const webkit = (globalThis as typeof globalThis & {
		webkit: { messageHandlers: { workspace: { postMessage(data: unknown): Promise<NativeReply<T>> } } };
	}).webkit;
	const reply = await webkit.messageHandlers.workspace.postMessage({ action, ...args });
	if (reply.error) {
		const codes: Record<string, FileSystemProviderErrorCode> = {
			missing: FileSystemProviderErrorCode.FileNotFound,
			exists: FileSystemProviderErrorCode.FileExists,
			denied: FileSystemProviderErrorCode.NoPermissions,
			directory: FileSystemProviderErrorCode.FileIsADirectory,
		};
		throw createFileSystemProviderError(reply.error, codes[reply.code ?? ''] ?? FileSystemProviderErrorCode.Unknown);
	}
	return reply.value as T;
}

export class IPhoneFiles extends Disposable implements IFileSystemProviderWithFileReadWriteCapability {
	readonly capabilities = FileSystemProviderCapabilities.FileReadWrite;
	readonly onDidChangeCapabilities = Event.None;
	private readonly changed = this._register(new Emitter<readonly IFileChange[]>());
	readonly onDidChangeFile = this.changed.event;
	private readonly versions = new Map<string, string>();

	constructor() {
		super();
		const receive = (event: EventFromNative) => this.changed.fire(event.detail.map(change => ({
			resource: URI.from({ scheme: 'iphone', path: change.path }), type: change.type
		})));
		const listener = (event: globalThis.Event) => receive(event as EventFromNative);
		globalThis.addEventListener('iphone-files', listener);
		this._register(toDisposable(() => globalThis.removeEventListener('iphone-files', listener)));
	}

	watch(resource: URI): IDisposable {
		const id = Math.random().toString(36).slice(2);
		void iphone('watch', { id, path: resource.path }).catch(() => { });
		return toDisposable(() => void iphone('unwatch', { id }).catch(() => { }));
	}

	stat(uri: URI): Promise<IStat> { return iphone('stat', { path: uri.path }); }
	readdir(uri: URI): Promise<[string, FileType][]> { return iphone('readdir', { path: uri.path }); }
	mkdir(uri: URI): Promise<void> { return iphone('mkdir', { path: uri.path }); }
	delete(uri: URI, options: { recursive: boolean }): Promise<void> {
		return iphone('delete', { path: uri.path, recursive: options.recursive });
	}
	rename(from: URI, to: URI, options: { overwrite: boolean }): Promise<void> {
		return iphone('rename', { path: from.path, to: to.path, overwrite: options.overwrite });
	}
	async readFile(uri: URI): Promise<Uint8Array> {
		const file = await iphone<{ data: string; version: string }>('read', { path: uri.path });
		this.versions.set(uri.path, file.version);
		return decodeBase64(file.data).buffer;
	}
	async writeFile(uri: URI, data: Uint8Array, options: { create: boolean; overwrite: boolean }): Promise<void> {
		const version = await iphone<string>('write', {
			path: uri.path, data: encodeBase64(VSBuffer.wrap(data)), create: options.create, overwrite: options.overwrite,
			expected: this.versions.get(uri.path)
		});
		this.versions.set(uri.path, version);
	}
}

export class IPhoneCommittedFiles implements IFileSystemProviderWithFileReadWriteCapability {
	readonly capabilities = FileSystemProviderCapabilities.FileReadWrite | FileSystemProviderCapabilities.Readonly;
	readonly onDidChangeCapabilities = Event.None;
	readonly onDidChangeFile = Event.None;
	watch(): IDisposable { return toDisposable(() => {}); }
	stat(uri: URI): Promise<IStat> {
		if (uri.query === 'empty') { return Promise.resolve({ type: FileType.File, ctime: 0, mtime: 0, size: 0 }); }
		return iphone('committedFileStat', { path: uri.path, revision: uri.query });
	}
	async readFile(uri: URI): Promise<Uint8Array> {
		if (uri.query === 'empty') { return new Uint8Array(); }
		return decodeBase64(await iphone<string>('committedFileRead', { path: uri.path, revision: uri.query })).buffer;
	}
	async readdir(): Promise<[string, FileType][]> { return []; }
	async mkdir(): Promise<void> { throw this.readOnly(); }
	async delete(): Promise<void> { throw this.readOnly(); }
	async rename(): Promise<void> { throw this.readOnly(); }
	async writeFile(): Promise<void> { throw this.readOnly(); }
	private readOnly() {
		return createFileSystemProviderError('Committed files are read-only.', FileSystemProviderErrorCode.NoPermissions);
	}
}

interface EventFromNative extends CustomEvent {
	detail: { path: string; type: FileChangeType }[];
}

interface SearchMatch {
	path: string;
	line: number;
	column: number;
	length: number;
	text: string;
}

class IPhoneSearch implements ISearchResultProvider {
	async getAIName(): Promise<undefined> { return undefined; }
	async clearCache(): Promise<void> { }
	async fileSearch(query: IFileQuery, token?: CancellationToken): Promise<ISearchComplete> {
		const paths = await iphone<string[]>('fileSearch', { query: query.filePattern ?? '', limit: query.maxResults ?? 500 });
		return {
			results: token?.isCancellationRequested ? [] : paths.map(path => ({ resource: URI.from({ scheme: 'iphone', path }) })),
			messages: []
		};
	}
	async textSearch(query: ITextQuery, onProgress?: (item: ISearchProgressItem) => void, token?: CancellationToken): Promise<ISearchComplete> {
		const pattern = query.contentPattern;
		const matches = await iphone<SearchMatch[]>('textSearch', {
			query: pattern.pattern, regex: !!pattern.isRegExp, caseSensitive: !!pattern.isCaseSensitive,
			wordMatch: !!pattern.isWordMatch, limit: query.maxResults ?? 500
		});
		const files = new Map<string, { resource: URI; results: TextSearchMatch[] }>();
		for (const match of matches) {
			if (token?.isCancellationRequested) { break; }
			let file = files.get(match.path);
			if (!file) {
				file = { resource: URI.from({ scheme: 'iphone', path: match.path }), results: [] };
				files.set(match.path, file);
			}
			file.results.push(new TextSearchMatch(match.text, {
				startLineNumber: match.line, endLineNumber: match.line,
				startColumn: match.column, endColumn: match.column + match.length
			}, query.previewOptions));
		}
		const results = [...files.values()];
		results.forEach(result => onProgress?.(result));
		return { results, messages: [], limitHit: matches.length >= (query.maxResults ?? 500) };
	}
}

export function registerIPhoneSearch(instantiationService: IInstantiationService): IDisposable[] {
	return instantiationService.invokeFunction(accessor => {
		const service = accessor.get(ISearchService);
		const editor = accessor.get(IEditorService);
		const provider = new IPhoneSearch();
		const notifications = accessor.get(INotificationService);
		return [
			service.registerSearchResultProvider('iphone', SearchProviderType.file, provider),
			service.registerSearchResultProvider('iphone', SearchProviderType.text, provider),
			registerLocalDefinitions(accessor),
			installMobileEditing(editor, accessor.get(ICodeEditorService), accessor.get(ILanguageFeaturesService), accessor.get(ICommandService),
				() => iphone<string>('readEditorClipboard'),
				async text => { await iphone('writeEditorClipboard', { text }); },
				error => notifications.error(error instanceof Error ? error : String(error))),
			editor.onDidActiveEditorChange(() => globalThis.dispatchEvent(new CustomEvent('iphone-editor-changed')))
		];
	});
}
