// Shared drawing path for the custom AppKit faceplate and its controls.
#pragma once
#import <AppKit/AppKit.h>
#include <cmath>
namespace w8 {
inline void drawPanelLabel(NSString *text, NSRect rect, NSFont *typeface, NSColor *color,
                           NSTextAlignment align, CGFloat tracking) {
    if (!text.length || NSIsEmptyRect(rect)) return;

    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = align;
    style.lineBreakMode = NSLineBreakByTruncatingTail;

    // A dictionary literal raises an exception if a drawing attribute is nil.
    // Keyed subscripting omits absent values so AppKit can use its text defaults.
    NSMutableDictionary<NSAttributedStringKey,id> *attrs = [NSMutableDictionary dictionaryWithCapacity:4];
    attrs[NSFontAttributeName] = typeface ?: [NSFont systemFontOfSize:NSFont.systemFontSize];
    attrs[NSForegroundColorAttributeName] = color ?: NSColor.labelColor;
    attrs[NSParagraphStyleAttributeName] = style;
    attrs[NSKernAttributeName] = @(tracking);

    CGFloat h = std::ceil([text sizeWithAttributes:attrs].height);
    NSRect line = NSMakeRect(NSMinX(rect), NSMidY(rect) - h/2, NSWidth(rect), h);
    [text drawInRect:line withAttributes:attrs];
}
}
