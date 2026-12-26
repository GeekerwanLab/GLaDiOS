// The macOS launcher supplies a title even on image-only buttons. Preserve
// the accessible label without covering the original image with a title.
- (void)setImage:(NSImage *)image {
    _icon = image;
    AKOnMain(^{ [self ak_apply]; });
}
- (void)setAlternateImage:(NSImage *)image {
    _pressedIcon = image;
    AKOnMain(^{ [self ak_apply]; });
}
- (void)setImagePosition:(NSInteger)position {
    _position = position;
    AKOnMain(^{ [self ak_apply]; });
}
- (void)setBordered:(BOOL)bordered {
    _borderless = !bordered;
    AKOnMain(^{ [self ak_apply]; });
}
- (UIImage *)deck_icon:(NSImage *)image {
    CGImageRef pixels = [image CGImageForProposedRect:NULL context:nil hints:nil];
    if (!pixels || image.size.width <= 0) return nil;
    CGFloat scale = CGImageGetWidth(pixels) / image.size.width;
    return [[UIImage imageWithCGImage:pixels scale:scale orientation:UIImageOrientationUp]
        imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}
- (void)deck_applyImage:(UIButtonConfiguration *)configuration to:(UIButton *)button {
    UIImage *normal = _position ? [self deck_icon:_icon] : nil;
    UIImage *alternate = _position ? [self deck_icon:_pressedIcon] : nil;
    BOOL vertical = _position == 4 || _position == 5;
    if (vertical) configuration.imagePlacement = _position == 4 ? NSDirectionalRectEdgeBottom : NSDirectionalRectEdgeTop;
    else if (_position == 3 || _position == 8) configuration.imagePlacement = NSDirectionalRectEdgeTrailing;
    CGSize size = self.frame.size;
    CGFloat labelWidth = [self.title sizeWithAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:17]}].width;
    CGFloat width = MAX(configuration.attributedTitle.size.width, labelWidth);
    CGFloat required = vertical ? MAX(normal.size.width, width) : normal.size.width + width;
    BOOL iconOnly = _position == 1 || _position == 6 ||
        (size.width > 0 && required + 12 > size.width && normal.size.width >= size.width * .4);
    if (iconOnly && normal) {
        button.accessibilityLabel = self.title;
        configuration.attributedTitle = nil;
        configuration.contentInsets = NSDirectionalEdgeInsetsZero;
    } else {
        button.accessibilityLabel = nil;
    }
    configuration.image = normal;
    configuration.titleLineBreakMode = NSLineBreakByTruncatingTail;
    button.configurationUpdateHandler = alternate ? ^(UIButton *control) {
        UIButtonConfiguration *current = control.configuration;
        current.image = control.highlighted ? alternate : normal;
        control.configuration = current;
    } : (UIButtonConfigurationUpdateHandler)nil;
}
