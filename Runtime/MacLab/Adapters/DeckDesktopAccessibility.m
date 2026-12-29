// SPDX-License-Identifier: GPL-3.0-only
// Native desktop roles used for in-process accessibility trees.
#import <UIKit/UIKit.h>
#define AX_ROLE(name) NSString *const NSAccessibility##name##Role = @"AX" #name
#define AX_SUBROLE(name) NSString *const NSAccessibility##name##Subrole = @"AX" #name
#define AX_NOTICE(name) NSString *const NSAccessibility##name##Notification = @"AX" #name
AX_ROLE(LayoutArea);
AX_ROLE(Window);
AX_SUBROLE(TextLink);
NSString *NSAccessibilityRoleDescription(NSString *role, NSString *subrole) {
    NSString *name = subrole.length && ![subrole isEqualToString:@"AXUnknown"] ? subrole : role;
    if (name.length > 2 && [name hasPrefix:@"AX"]) return [name substringFromIndex:2];
    return name;
}
AX_ROLE(Button);
AX_ROLE(Cell);
AX_ROLE(CheckBox);
AX_ROLE(ColorWell);
AX_ROLE(ComboBox);
AX_ROLE(Group);
AX_ROLE(Image);
AX_ROLE(Incrementor);
AX_ROLE(LevelIndicator);
AX_ROLE(Link);
AX_ROLE(List);
AX_ROLE(MenuBar);
AX_ROLE(MenuItem);
AX_ROLE(Menu);
AX_ROLE(Outline);
AX_ROLE(PopUpButton);
AX_ROLE(ProgressIndicator);
AX_ROLE(RadioButton);
AX_ROLE(RadioGroup);
AX_ROLE(Row);
AX_ROLE(ScrollBar);
AX_ROLE(ScrollArea);
AX_ROLE(Slider);
AX_ROLE(Splitter);
AX_ROLE(StaticText);
AX_ROLE(TabGroup);
AX_ROLE(Table);
AX_ROLE(TextArea);
AX_ROLE(TextField);
AX_ROLE(Toolbar);
AX_ROLE(Unknown);
AX_SUBROLE(Dialog);
AX_SUBROLE(OutlineRow);
AX_SUBROLE(SearchField);
AX_SUBROLE(SecureTextField);
AX_SUBROLE(Switch);
AX_SUBROLE(TabButton);
AX_SUBROLE(Toggle);
AX_SUBROLE(TableRow);
AX_SUBROLE(Unknown);
AX_NOTICE(AnnouncementRequested);
AX_NOTICE(FocusedUIElementChanged);
AX_NOTICE(LayoutChanged);
AX_NOTICE(SelectedRowsChanged);
AX_NOTICE(SelectedTextChanged);
AX_NOTICE(TitleChanged);
AX_NOTICE(UIElementDestroyed);
AX_NOTICE(ValueChanged);
NSString *const NSAccessibilityPriorityKey = @"AXPriorityKey";
NSString *const NSAccessibilityAnnouncementKey = @"AXAnnouncementKey";
NSString *const NSAccessibilityUIElementsKey = @"AXUIElementsKey";
void NSAccessibilityPostNotificationWithUserInfo(id element, NSString *name, NSDictionary *values) {
    if (!UIAccessibilityIsVoiceOverRunning()) return;
    BOOL announcement = [name isEqual:NSAccessibilityAnnouncementRequestedNotification];
    id value = announcement ? values[NSAccessibilityAnnouncementKey] : nil;
    if (announcement && ![value isKindOfClass:NSString.class]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive)
            UIAccessibilityPostNotification(announcement ? UIAccessibilityAnnouncementNotification :
                UIAccessibilityLayoutChangedNotification, value);
    });
}
void NSAccessibilityPostNotification(id element, NSString *name) {
    NSAccessibilityPostNotificationWithUserInfo(element, name, nil);
}

// Desktop engines create NSAccessibilityElement subclasses at image load.
// Keep a separate object tree for the guest and expose its ordinary labels,
// actions and state through NSObject's UIKit accessibility API.
@interface NSAccessibilityElement : NSObject
@property(nonatomic, weak) id accessibilityParent;
@property(nonatomic, copy) NSString *accessibilityRole;
@property(nonatomic, copy) NSString *accessibilitySubrole;
@property(nonatomic, copy) NSString *accessibilityValueDescription;
@property(nonatomic, copy) NSArray *accessibilityTabs;
@property(nonatomic, copy) NSArray *accessibilityChildren;
@property(nonatomic, getter=isAccessibilityEnabled) BOOL accessibilityEnabled;
@property(nonatomic, getter=isAccessibilitySelected) BOOL accessibilitySelected;
@property(nonatomic, getter=isAccessibilityExpanded) BOOL accessibilityExpanded;
@property(nonatomic, getter=isAccessibilityFocused) BOOL accessibilityFocused;
@property(nonatomic) CGRect accessibilityFrameInParentSpace;
@end

@implementation NSAccessibilityElement
+ (instancetype)accessibilityElementWithRole:(NSString *)role frame:(CGRect)frame
                                       label:(NSString *)label parent:(id)parent {
    NSAccessibilityElement *element = [self new];
    element.isAccessibilityElement = YES;
    element.accessibilityRole = role;
    element.accessibilityFrame = frame;
    element.accessibilityLabel = label;
    element.accessibilityParent = parent;
    return element;
}

- (instancetype)init {
    if ((self = [super init])) self.isAccessibilityElement = YES;
    return self;
}

- (void)updateTraits {
    UIAccessibilityTraits flags = UIAccessibilityTraitNone;
    if ([_accessibilityRole isEqual:NSAccessibilityButtonRole] ||
        [_accessibilityRole isEqual:NSAccessibilityCheckBoxRole] ||
        [_accessibilityRole isEqual:NSAccessibilityRadioButtonRole])
        flags |= UIAccessibilityTraitButton;
    else if ([_accessibilityRole isEqual:NSAccessibilityLinkRole]) flags |= UIAccessibilityTraitLink;
    else if ([_accessibilityRole isEqual:NSAccessibilityImageRole]) flags |= UIAccessibilityTraitImage;
    else if ([_accessibilityRole isEqual:NSAccessibilityStaticTextRole]) flags |= UIAccessibilityTraitStaticText;
    else if ([_accessibilityRole isEqual:NSAccessibilitySliderRole] ||
             [_accessibilityRole isEqual:NSAccessibilityIncrementorRole])
        flags |= UIAccessibilityTraitAdjustable;
    if (_accessibilitySelected) flags |= UIAccessibilityTraitSelected;
    if (!_accessibilityEnabled) flags |= UIAccessibilityTraitNotEnabled;
    self.accessibilityTraits = flags;
}
- (void)setAccessibilityRole:(NSString *)value {
    _accessibilityRole = [value copy];
    [self updateTraits];
}
- (void)setAccessibilityEnabled:(BOOL)value {
    _accessibilityEnabled = value;
    [self updateTraits];
}
- (void)setAccessibilitySelected:(BOOL)value {
    _accessibilitySelected = value;
    [self updateTraits];
}
- (void)setAccessibilityHelp:(NSString *)value { self.accessibilityHint = value; }
- (NSString *)accessibilityHelp { return self.accessibilityHint; }
- (void)setAccessibilityChildren:(NSArray *)children {
    _accessibilityChildren = [children copy];
    self.accessibilityElements = _accessibilityChildren;
}
- (void)accessibilityAddChildElement:(NSAccessibilityElement *)child {
    if (!child || child == self || [(self.accessibilityChildren ?: @[]) indexOfObjectIdenticalTo:child] != NSNotFound) return;
    child.accessibilityParent = self;
    self.accessibilityChildren = [(self.accessibilityChildren ?: @[]) arrayByAddingObject:child];
}
- (void)setAccessibilityParent:(id)parent withIndex:(NSInteger)index {
    if (parent == self) return;
    self.accessibilityParent = parent;
    if (![parent isKindOfClass:NSAccessibilityElement.class]) return;
    NSAccessibilityElement *group = parent;
    NSMutableArray *items = [group.accessibilityChildren mutableCopy] ?: [NSMutableArray array];
    [items removeObjectIdenticalTo:self];
    NSUInteger slot = index < 0 ? items.count : MIN((NSUInteger)index, items.count);
    [items insertObject:self atIndex:slot];
    group.accessibilityChildren = items;
}
- (void)setAccessibilityFrameInParentSpace:(CGRect)frame {
    _accessibilityFrameInParentSpace = frame;
    id parent = self.accessibilityParent;
    CGRect outer = [parent respondsToSelector:@selector(accessibilityFrame)] ? [parent accessibilityFrame] : CGRectZero;
    self.accessibilityFrame = CGRectOffset(frame, outer.origin.x, outer.origin.y);
}
- (BOOL)accessibilityPerformPress { return NO; }
- (BOOL)accessibilityPerformCancel { return NO; }
- (BOOL)accessibilityPerformIncrement { return NO; }
- (BOOL)accessibilityPerformDecrement { return NO; }
- (BOOL)accessibilityActivate { return [self accessibilityPerformPress]; }
- (BOOL)accessibilityPerformEscape { return [self accessibilityPerformCancel]; }
- (void)accessibilityIncrement { [self accessibilityPerformIncrement]; }
- (void)accessibilityDecrement { [self accessibilityPerformDecrement]; }
@end
