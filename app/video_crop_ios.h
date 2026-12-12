// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_VIDEO_CROP_IOS_H
#define VOLT_VIDEO_CROP_IOS_H

static const CGRect volt_full_video_frame = {{0, 0}, {1, 1}};

static CGRect volt_video_subrect(CGRect frame, CGRect normalized) {
	return CGRectMake(frame.origin.x + normalized.origin.x * frame.size.width,
		frame.origin.y + normalized.origin.y * frame.size.height,
		normalized.size.width * frame.size.width, normalized.size.height * frame.size.height);
}

static CGFloat volt_crop_clamp(CGFloat value, CGFloat low, CGFloat high) {
	return MAX(low, MIN(value, high));
}

static int volt_crop_nearest_edge(CGFloat point, CGFloat first, CGFloat last) {
	CGFloat a = fabs(point - first), b = fabs(point - last);
	return MIN(a, b) > 22 ? 0 : a < b ? -1 : 1;
}

@interface VoltVideoCropView : UIView {
	CGRect initialCrop;
	int horizontalEdge;
	int verticalEdge;
	BOOL dragging;
}
@property(nonatomic, assign) CGRect crop;
@property(nonatomic, assign) CGSize videoSize;
@property(nonatomic, readonly) UIPanGestureRecognizer *pan;
- (void)resetCrop;
@end

@implementation VoltVideoCropView

- (instancetype)initWithFrame:(CGRect)frame {
	self = [super initWithFrame:frame];
	if (self) {
		_crop = volt_full_video_frame;
		self.opaque = NO;
		self.contentMode = UIViewContentModeRedraw;
		self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		self.userInteractionEnabled = NO;
		_pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragCrop:)];
		_pan.maximumNumberOfTouches = 1;
		[self addGestureRecognizer:_pan];
		[_pan release];
	}
	return self;
}

- (void)setCrop:(CGRect)crop {
	_crop = crop;
	[self setNeedsDisplay];
}

- (void)resetCrop {
	self.crop = volt_full_video_frame;
}

- (CGRect)videoFrame {
	CGRect actual = ((AVPlayerLayer *)self.superview.layer).videoRect;
	if (!CGRectIsEmpty(actual)) return actual;
	return AVMakeRectWithAspectRatioInsideRect(self.videoSize, self.bounds);
}

- (void)drawRect:(CGRect)dirty {
	CGRect frame = [self videoFrame];
	if (CGRectIsEmpty(frame)) return;
	CGRect outline = volt_video_subrect(frame, self.crop);
	CGContextRef graphics = UIGraphicsGetCurrentContext();
	CGContextSetRGBFillColor(graphics, 0, 0, 0, 0.6);
	CGContextAddRect(graphics, frame);
	CGContextAddRect(graphics, outline);
	CGContextEOFillPath(graphics);
	if (!self.userInteractionEnabled) return;
	CGContextSetStrokeColorWithColor(graphics, UIColor.whiteColor.CGColor);
	CGContextSetLineWidth(graphics, 1);
	CGContextStrokeRect(graphics, outline);
	CGContextSetLineWidth(graphics, 3);
	CGFloat length = MIN(12, MIN(outline.size.width, outline.size.height) / 2);
	for (int row = 0; row < 2; row++) {
		CGFloat y = row == 0 ? CGRectGetMinY(outline) : CGRectGetMaxY(outline);
		CGFloat dy = row == 0 ? length : -length;
		for (int col = 0; col < 2; col++) {
			CGFloat x = col == 0 ? CGRectGetMinX(outline) : CGRectGetMaxX(outline);
			CGFloat dx = col == 0 ? length : -length;
			CGContextMoveToPoint(graphics, x + dx, y);
			CGContextAddLineToPoint(graphics, x, y);
			CGContextAddLineToPoint(graphics, x, y + dy);
		}
	}
	CGContextStrokePath(graphics);
}

- (void)dragCrop:(UIPanGestureRecognizer *)gesture {
	CGRect frame = [self videoFrame];
	if (CGRectIsEmpty(frame)) return;
	CGPoint delta = [gesture translationInView:self];
	if (gesture.state == UIGestureRecognizerStateBegan) {
		CGPoint location = [gesture locationInView:self];
		CGPoint first = CGPointMake(location.x - delta.x, location.y - delta.y);
		CGRect outline = volt_video_subrect(frame, self.crop);
		dragging = CGRectContainsPoint(CGRectInset(outline, -22, -22), first);
		horizontalEdge = volt_crop_nearest_edge(first.x, CGRectGetMinX(outline), CGRectGetMaxX(outline));
		verticalEdge = volt_crop_nearest_edge(first.y, CGRectGetMinY(outline), CGRectGetMaxY(outline));
		initialCrop = self.crop;
	}
	if (!dragging || gesture.state == UIGestureRecognizerStateCancelled) return;

	CGFloat dx = delta.x / frame.size.width, dy = delta.y / frame.size.height;
	CGFloat left = CGRectGetMinX(initialCrop), right = CGRectGetMaxX(initialCrop);
	CGFloat top = CGRectGetMinY(initialCrop), bottom = CGRectGetMaxY(initialCrop);
	if (horizontalEdge == 0 && verticalEdge == 0) {
		self.crop = CGRectOffset(initialCrop, volt_crop_clamp(dx, -left, 1 - right),
			volt_crop_clamp(dy, -top, 1 - bottom));
	} else {
		const CGFloat minimum = 0.1;
		if (horizontalEdge < 0) left = volt_crop_clamp(left + dx, 0, right - minimum);
		if (horizontalEdge > 0) right = volt_crop_clamp(right + dx, left + minimum, 1);
		if (verticalEdge < 0) top = volt_crop_clamp(top + dy, 0, bottom - minimum);
		if (verticalEdge > 0) bottom = volt_crop_clamp(bottom + dy, top + minimum, 1);
		self.crop = CGRectMake(left, top, right - left, bottom - top);
	}
}

@end

#endif
