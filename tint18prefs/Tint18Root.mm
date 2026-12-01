#import <Preferences/PSListController.h>

@interface Tint18RootListController : PSListController
@end

@implementation Tint18RootListController
- (NSArray *)specifiers {
	if (!_specifiers) {
		_specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
	}
	return _specifiers;
}
@end
