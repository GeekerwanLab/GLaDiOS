// SPDX-License-Identifier: GPL-3.0-only
#include <assert.h>
#import "DeckDesktopAccessibility.m"
@interface TestControl: NSAccessibilityElement
@property(nonatomic) NSInteger count;
@end
@implementation TestControl
- (BOOL)accessibilityPerformPress { ++self.count; return YES; }
- (BOOL)accessibilityPerformCancel { self.count = 0; return YES; }
- (BOOL)accessibilityPerformIncrement { ++self.count; return YES; }
- (BOOL)accessibilityPerformDecrement { --self.count; return YES; }
@end
int main(void) {
    @autoreleasepool {
        assert([NSAccessibilityLayoutAreaRole isEqual:@"AXLayoutArea"]);
        assert([NSAccessibilityWindowRole isEqual:@"AXWindow"]);
        assert([NSAccessibilityTextLinkSubrole isEqual:@"AXTextLink"]);
        assert([NSAccessibilityRoleDescription(NSAccessibilityWindowRole, nil) isEqual:@"Window"]);
        assert([NSAccessibilityRoleDescription(NSAccessibilityLinkRole, NSAccessibilityTextLinkSubrole) isEqual:@"TextLink"]);
        assert([NSAccessibilityRoleDescription(NSAccessibilityButtonRole, @"AXUnknown") isEqual:@"Button"]);
        assert([NSAccessibilityLayoutChangedNotification isEqual:@"AXLayoutChanged"]);
        assert([NSAccessibilityUIElementsKey isEqual:@"AXUIElementsKey"]);
        assert([NSAccessibilityAnnouncementKey isEqual:@"AXAnnouncementKey"]);
        assert([NSAccessibilityPriorityKey isEqual:@"AXPriorityKey"]);
        NSAccessibilityElement *group = [NSAccessibilityElement new];
        group.accessibilityFrame = CGRectMake(5, 10, 100, 100);
        TestControl *button = [TestControl accessibilityElementWithRole:NSAccessibilityButtonRole
                                                                frame:CGRectMake(7, 14, 34, 42)
                                                                label:@"Play" parent:group];
        assert(button.isAccessibilityElement && button.accessibilityParent == group);
        assert([button.accessibilityLabel isEqual:@"Play"]);
        assert(CGRectEqualToRect(button.accessibilityFrame, CGRectMake(7, 14, 34, 42)));
        [group accessibilityAddChildElement:button];
        [group accessibilityAddChildElement:button];
        assert(group.accessibilityChildren.count == 1 && group.accessibilityElements.firstObject == button);
        button.accessibilityEnabled = YES;
        button.accessibilitySelected = YES;
        assert((button.accessibilityTraits & UIAccessibilityTraitButton) != 0);
        assert((button.accessibilityTraits & UIAccessibilityTraitSelected) != 0);
        assert(!(button.accessibilityTraits & UIAccessibilityTraitNotEnabled));
        button.accessibilityEnabled = NO;
        assert(button.accessibilityTraits & UIAccessibilityTraitNotEnabled);
        button.accessibilityHelp = @"Tap to start";
        assert([button.accessibilityHint isEqual:@"Tap to start"]);
        button.accessibilityFrameInParentSpace = CGRectMake(6, 9, 31, 48);
        assert(CGRectEqualToRect(button.accessibilityFrame, CGRectMake(11, 19, 31, 48)));
        NSAccessibilityElement *other = [NSAccessibilityElement new];
        [other setAccessibilityParent:group withIndex:0];
        assert(group.accessibilityChildren.count == 2 && group.accessibilityChildren.firstObject == other);
        assert([button accessibilityActivate] && button.count == 1);
        [button accessibilityIncrement];
        assert(button.count == 2);
        [button accessibilityDecrement];
        assert(button.count == 1);
        assert([button accessibilityPerformEscape] && button.count == 0);
        puts("PASS: AppKit layout events, accessibility tree, state, frame and UIKit actions");
    }
}
