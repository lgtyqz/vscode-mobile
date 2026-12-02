import { EditorOption } from '../../common/config/editorOptions.js';
import { Position } from '../../common/core/position.js';
import { PositionAffinity } from '../../common/model.js';
import type { ViewContext } from '../../common/viewModel/viewContext.js';
import type { CoordinatesRelativeToEditor } from '../editorDom.js';
import type { IPointerHandlerHelper } from './mouseHandler.js';

// Touch page coordinates and the root's rectangle share the same document origin.
// WebKit's touch client coordinates can use a different origin when the keyboard pans the page.
export function clientPointFromPage(point: { pageX: number; pageY: number }, document: Document) {
	const root = document.documentElement.getBoundingClientRect();
	return { x: point.pageX + root.left, y: point.pageY + root.top };
}

export function renderedTouchPosition(context: ViewContext, helper: IPointerHandlerHelper, point: CoordinatesRelativeToEditor) {
	const { viewLayout, viewModel } = context;
	const contentLeft = context.configuration.options.get(EditorOption.layoutInfo).contentLeft;
	if (point.x < contentLeft) { return null; }

	const documentY = point.y + viewLayout.getCurrentScrollTop();
	const line = viewLayout.getLineNumberAtVerticalOffset(documentY);
	let first = viewModel.getLineMinColumn(line);
	let last = viewModel.getLineMaxColumn(line);
	if (viewLayout.isAfterLines(documentY)) { return new Position(line, last); }
	if (first === last) { return new Position(line, first); }
	// Visual columns in bidirectional lines are not ordered by model column.
	if (viewModel.getViewLineRenderingData(line).containsRTL) { return null; }

	const documentX = point.x + viewLayout.getCurrentScrollLeft() - contentLeft;
	const offset = (column: number) => helper.visibleRangeForPosition(line, column)?.left;
	// Search measured caret positions, including tabs and proportional glyphs.
	while (first + 1 < last) {
		const middle = Math.floor((first + last) / 2);
		const x = offset(middle);
		if (x === undefined) { return null; }
		if (x <= documentX) { first = middle; } else { last = middle; }
	}
	const left = offset(first);
	const right = offset(last);
	if (left === undefined || right === undefined) { return null; }
	const column = documentX - left < right - documentX ? first : last;
	return viewModel.normalizePosition(new Position(line, column), PositionAffinity.None);
}
