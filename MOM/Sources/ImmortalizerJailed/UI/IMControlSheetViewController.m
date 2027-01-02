//
//  IMControlSheetViewController.m
//  ImmortalizerJailed
//
//  Native inset-grouped settings sheet. Uses system table cells, semantic
//  colors and Dynamic Type so light/dark mode and accessibility are handled
//  by UIKit instead of custom cards or fixed border colors.
//

#import "IMControlSheetViewController.h"
#import "IMDiagnosticsSheetViewController.h"
#import "IMTheme.h"
#import "IMUI.h"
#import "IMState.h"
#import "IMKeepAlive.h"
#import "IMLocationKeepAlive.h"
#import "IMLog.h"
#import "Compat.h"
#import "IMStrings.h"

typedef NS_ENUM(NSInteger, IMControlRowKind) {
    IMControlRowKindHeader = 0,
    IMControlRowKindSwitch,
    IMControlRowKindChoice,
    IMControlRowKindAction,
    IMControlRowKindValueAction,
    IMControlRowKindWarningAction,
};

typedef NS_ENUM(NSInteger, IMControlRowTag) {
    IMControlRowTagNone = 0,
    IMControlRowTagEnableSwitch = 1,
    IMControlRowTagSuppressSwitch,
    IMControlRowTagLanguage,
    IMControlRowTagDiagnostics,
    IMControlRowTagGitHub,
    IMControlRowTagAudioHelp,
    IMControlRowTagClosePiP,
};

@interface IMControlRow : NSObject
@property (nonatomic, assign) IMControlRowKind kind;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *statusText;
@property (nonatomic, assign) IMControlRowTag rowTag;
@property (nonatomic, assign) IMStrategy strategy;
@property (nonatomic, assign) BOOL switchOn;
@property (nonatomic, assign) BOOL selected;
@property (nonatomic, assign) BOOL available;
@property (nonatomic, assign) BOOL destructive;
@end

@implementation IMControlRow
- (instancetype)init {
    self = [super init];
    if (self) {
        _available = YES;
        _strategy = IMStrategyNone;
    }
    return self;
}
@end

@interface IMControlHeaderCell : UITableViewCell
@property (nonatomic, strong) UIImageView *appIconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *bundleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
- (void)configureWithName:(NSString *)name bundle:(NSString *)bundle status:(NSString *)status enabled:(BOOL)enabled;
@end

@implementation IMControlHeaderCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.accessoryType = UITableViewCellAccessoryNone;

        _appIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _appIconView.translatesAutoresizingMaskIntoConstraints = NO;
        _appIconView.contentMode = UIViewContentModeScaleAspectFill;
        _appIconView.clipsToBounds = YES;
        _appIconView.layer.cornerRadius = 14;
        _appIconView.layer.cornerCurve = kCACornerCurveContinuous;
        [_appIconView.widthAnchor constraintEqualToConstant:60].active = YES;
        [_appIconView.heightAnchor constraintEqualToConstant:60].active = YES;

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.numberOfLines = 0;

        _bundleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _bundleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _bundleLabel.adjustsFontForContentSizeCategory = YES;
        _bundleLabel.textColor = UIColor.secondaryLabelColor;
        _bundleLabel.textAlignment = NSTextAlignmentCenter;
        _bundleLabel.numberOfLines = 0;

        _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.textAlignment = NSTextAlignmentCenter;
        _statusLabel.numberOfLines = 0;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_appIconView, _nameLabel, _bundleLabel, _statusLabel]];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 5;
        [stack setCustomSpacing:10 afterView:_appIconView];
        [self.contentView addSubview:stack];

        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:18],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-16],
            [stack.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:margins.leadingAnchor],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:margins.trailingAnchor],
        ]];
    }
    return self;
}

- (void)configureWithName:(NSString *)name bundle:(NSString *)bundle status:(NSString *)status enabled:(BOOL)enabled {
    UIImage *icon = [UIImage imageNamed:@"AppIcon60x60"];
    if (!icon) icon = [UIImage imageNamed:@"AppIcon"];
    if (icon) {
        self.appIconView.image = icon;
        self.appIconView.contentMode = UIViewContentModeScaleAspectFill;
        self.appIconView.tintColor = nil;
        self.appIconView.layer.cornerRadius = 14;
        self.appIconView.backgroundColor = UIColor.clearColor;
    } else {
        self.appIconView.image = [UIImage systemImageNamed:@"app.fill"];
        self.appIconView.contentMode = UIViewContentModeScaleAspectFit;
        self.appIconView.tintColor = UIColor.secondaryLabelColor;
        self.appIconView.layer.cornerRadius = 0;
        self.appIconView.backgroundColor = UIColor.clearColor;
    }
    self.nameLabel.text = name;
    self.bundleLabel.text = bundle;
    self.statusLabel.text = status;
    self.statusLabel.textColor = enabled ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
    self.accessibilityLabel = name;
    self.accessibilityValue = [NSString stringWithFormat:@"%@, %@", bundle, status];
}

@end

@interface IMControlSheetViewController ()
@property (nonatomic, copy) NSArray<NSArray<IMControlRow *> *> *sections;
@property (nonatomic, copy) NSArray<id> *sectionHeaders;
@property (nonatomic, copy) NSArray<id> *sectionFooters;
@end

@implementation IMControlSheetViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = IMLocalized(@"Immortalizer");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                          target:self
                                                                          action:@selector(doneTapped)];
    self.navigationItem.rightBarButtonItem = done;

    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.sectionHeaderHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedSectionHeaderHeight = 36;
    self.tableView.sectionFooterHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedSectionFooterHeight = 36;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(stateChanged:)
                                                 name:IMStateDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(languageChanged:)
                                                 name:IMLanguageDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(stateChanged:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];

    [self applyTextDirection];
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTextDirection];
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        [[NSNotificationCenter defaultCenter] postNotificationName:IMSheetDidDismissNotification object:self];
    }
}

#pragma mark - Notifications

- (void)stateChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stateChanged:notification];
        });
        return;
    }
    if (!self.isViewLoaded || self.view.window == nil) return;
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)languageChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self languageChanged:notification];
        });
        return;
    }
    self.title = IMLocalized(@"Immortalizer");
    [self applyTextDirection];
    if (!self.isViewLoaded) return;
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)applyTextDirection {
    UISemanticContentAttribute attribute = IMIsRightToLeft() ? UISemanticContentAttributeForceRightToLeft : UISemanticContentAttributeForceLeftToRight;
    self.view.semanticContentAttribute = attribute;
    self.tableView.semanticContentAttribute = attribute;
    self.navigationController.navigationBar.semanticContentAttribute = attribute;
}

#pragma mark - Content

- (void)rebuildSections {
    IMState *state = IMState.shared;
    NSMutableArray<NSArray<IMControlRow *> *> *sections = [NSMutableArray array];
    NSMutableArray<id> *headers = [NSMutableArray array];
    NSMutableArray<id> *footers = [NSMutableArray array];
    id none = [NSNull null];

    // App identity header.
    IMControlRow *header = [[IMControlRow alloc] init];
    header.kind = IMControlRowKindHeader;
    header.title = state.appName;
    header.subtitle = state.bundleIdentifier;
    header.statusText = state.enabled ? IMLocalized(@"Immortalized") : IMLocalized(@"At rest");
    header.switchOn = state.enabled;
    [sections addObject:@[header]];
    [headers addObject:none];
    [footers addObject:none];

    // Master switch.
    IMControlRow *enable = [[IMControlRow alloc] init];
    enable.kind = IMControlRowKindSwitch;
    enable.title = IMLocalized(@"Immortalize");
    enable.subtitle = IMLocalized(@"Keep this app running when it leaves the foreground.");
    enable.rowTag = IMControlRowTagEnableSwitch;
    enable.switchOn = state.enabled;
    [sections addObject:@[enable]];
    [headers addObject:none];
    [footers addObject:none];

    if (!state.hasAudioMode) {
        IMControlRow *warning = [[IMControlRow alloc] init];
        warning.kind = IMControlRowKindWarningAction;
        warning.title = IMLocalized(@"Background audio mode missing");
        warning.subtitle = IMLocalized(@"This IPA does not declare audio in UIBackgroundModes. Reliable backgrounding needs it. Add it before signing.");
        warning.rowTag = IMControlRowTagAudioHelp;
        [sections addObject:@[warning]];
        [headers addObject:none];
        [footers addObject:none];
    }

    // Mode picker.
    NSMutableArray<IMControlRow *> *modeRows = [NSMutableArray array];
    [modeRows addObject:[self choiceRowForStrategy:IMStrategyAuto
                                              title:IMLocalized(@"Auto")
                                           subtitle:IMLocalized(@"Choose automatically")
                                          available:YES
                                              state:state]];
    [modeRows addObject:[self choiceRowForStrategy:IMStrategyAppAudio
                                              title:IMLocalized(@"App audio")
                                           subtitle:[self subtitleForStrategy:IMStrategyAppAudio state:state]
                                          available:state.hasAudioMode
                                              state:state]];
    [modeRows addObject:[self choiceRowForStrategy:IMStrategySilentAudio
                                              title:IMLocalized(@"Silent audio")
                                           subtitle:[self subtitleForStrategy:IMStrategySilentAudio state:state]
                                          available:state.hasAudioMode
                                              state:state]];
    [modeRows addObject:[self choiceRowForStrategy:IMStrategyPiP
                                              title:IMLocalized(@"Picture in Picture")
                                           subtitle:[self subtitleForStrategy:IMStrategyPiP state:state]
                                          available:(state.pipAvailable && state.hasAudioMode)
                                              state:state]];
    [modeRows addObject:[self choiceRowForStrategy:IMStrategyLocation
                                              title:IMLocalized(@"Location")
                                           subtitle:[self subtitleForStrategy:IMStrategyLocation state:state]
                                          available:(state.hasLocationMode && state.locationUsageDeclared)
                                              state:state]];
    if (state.pictureInPictureRunning) {
        IMControlRow *closePiP = [[IMControlRow alloc] init];
        closePiP.kind = IMControlRowKindAction;
        closePiP.title = IMLocalized(@"Close PiP window");
        closePiP.subtitle = IMLocalized(@"You can also tap the window and use its X button.");
        closePiP.rowTag = IMControlRowTagClosePiP;
        closePiP.destructive = YES;
        [modeRows addObject:closePiP];
    }
    [sections addObject:modeRows];
    [headers addObject:IMLocalized(@"Mode")];
    NSMutableString *modeFooter = [NSMutableString stringWithFormat:@"%@\n%@",
                                   IMLocalized(@"Auto picks the best option this app supports."),
                                   [NSString stringWithFormat:IMLocalized(@"Active: %@"), state.activeStrategyDescription]];
    if (state.lastError.length > 0) {
        [modeFooter appendFormat:@"\n%@", state.lastError];
    }
    [footers addObject:modeFooter];

    // Lifecycle suppression.
    IMControlRow *suppress = [[IMControlRow alloc] init];
    suppress.kind = IMControlRowKindSwitch;
    suppress.title = IMLocalized(@"Aggressive lifecycle suppression");
    suppress.subtitle = IMLocalized(@"Hide resign-active and background notifications from the app. Improves iOS 26/27 reliability; turn it off if the app loses state.");
    suppress.rowTag = IMControlRowTagSuppressSwitch;
    suppress.switchOn = state.suppressLifecycle;
    [sections addObject:@[suppress]];
    [headers addObject:none];
    [footers addObject:none];

    // Language.
    IMControlRow *language = [[IMControlRow alloc] init];
    language.kind = IMControlRowKindValueAction;
    language.title = IMLocalized(@"Language");
    language.subtitle = IMLanguageName(IMSelectedLanguage());
    language.rowTag = IMControlRowTagLanguage;
    [sections addObject:@[language]];
    [headers addObject:none];
    [footers addObject:none];

    // Diagnostics / GitHub.
    IMControlRow *diagnostics = [[IMControlRow alloc] init];
    diagnostics.kind = IMControlRowKindAction;
    diagnostics.title = IMLocalized(@"Diagnostics");
    diagnostics.subtitle = IMLocalized(@"Inspect hooks, audio, and the recent log.");
    diagnostics.rowTag = IMControlRowTagDiagnostics;
    IMControlRow *github = [[IMControlRow alloc] init];
    github.kind = IMControlRowKindAction;
    github.title = @"GitHub";
    github.subtitle = nil;
    github.rowTag = IMControlRowTagGitHub;
    [sections addObject:@[diagnostics, github]];
    [headers addObject:none];
    [footers addObject:[NSString stringWithFormat:IMLocalized(@"Immortalizer %@ © Sergy  •  %@"), IMVersionString, IMOSVersionString()]];

    self.sections = sections;
    self.sectionHeaders = headers;
    self.sectionFooters = footers;
}

- (IMControlRow *)choiceRowForStrategy:(IMStrategy)strategy
                                 title:(NSString *)title
                              subtitle:(NSString *)subtitle
                             available:(BOOL)available
                                 state:(IMState *)state {
    IMControlRow *row = [[IMControlRow alloc] init];
    row.kind = IMControlRowKindChoice;
    row.title = title;
    row.subtitle = subtitle;
    row.strategy = strategy;
    row.available = available;
    row.selected = (state.preferredStrategy == strategy);
    return row;
}

#pragma mark - Table data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.sections[(NSUInteger)section].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    id value = self.sectionHeaders[(NSUInteger)section];
    return value == [NSNull null] ? nil : (NSString *)value;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    id value = self.sectionFooters[(NSUInteger)section];
    return value == [NSNull null] ? nil : (NSString *)value;
}

- (IMControlRow *)rowAtIndexPath:(NSIndexPath *)indexPath {
    return self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    IMControlRow *row = [self rowAtIndexPath:indexPath];

    if (row.kind == IMControlRowKindHeader) {
        static NSString *identifier = @"IMControlHeaderCell";
        IMControlHeaderCell *cell = (IMControlHeaderCell *)[tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[IMControlHeaderCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
        }
        [cell configureWithName:row.title ?: @"" bundle:row.subtitle ?: @"" status:row.statusText ?: @"" enabled:row.switchOn];
        return cell;
    }

    UIFont *titleFont = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    UIFont *detailFont = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];

    if (row.kind == IMControlRowKindValueAction) {
        static NSString *identifier = @"IMControlValueCell";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:identifier];
        }
        cell.textLabel.text = row.title;
        cell.textLabel.font = titleFont;
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.textLabel.textColor = UIColor.labelColor;
        cell.detailTextLabel.text = row.subtitle;
        cell.detailTextLabel.font = titleFont;
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityLabel = row.title;
        cell.accessibilityValue = row.subtitle;
        cell.accessibilityTraits = UIAccessibilityTraitButton;
        return cell;
    }

    static NSString *subtitleIdentifier = @"IMControlSubtitleCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:subtitleIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:subtitleIdentifier];
    }
    // Reset every property that a reused cell may carry over from another row.
    UIView *existingAccessory = cell.accessoryView;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.tintColor = nil;
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = titleFont;
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.font = detailFont;
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.textLabel.text = row.title;
    cell.detailTextLabel.text = row.subtitle;
    cell.accessibilityLabel = row.title;
    cell.accessibilityValue = row.subtitle;
    cell.accessibilityHint = nil;
    cell.accessibilityTraits = UIAccessibilityTraitButton;

    switch (row.kind) {
        case IMControlRowKindHeader:
            break;
        case IMControlRowKindSwitch: {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessibilityTraits = UIAccessibilityTraitNone;
            UISwitch *toggle = [existingAccessory isKindOfClass:[UISwitch class]] ? (UISwitch *)existingAccessory : nil;
            if (!toggle) {
                toggle = [[UISwitch alloc] initWithFrame:CGRectZero];
                [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
            }
            toggle.tag = row.rowTag;
            toggle.on = row.switchOn;
            toggle.accessibilityLabel = row.title;
            cell.accessoryView = toggle;
            break;
        }
        case IMControlRowKindChoice: {
            if (row.available) {
                cell.accessoryType = row.selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
                cell.textLabel.textColor = UIColor.labelColor;
                cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
                cell.accessibilityTraits = row.selected ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
            } else {
                cell.textLabel.textColor = UIColor.secondaryLabelColor;
                cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
                cell.accessibilityHint = row.subtitle;
                cell.accessibilityTraits = UIAccessibilityTraitButton;
            }
            break;
        }
        case IMControlRowKindAction: {
            if (row.destructive) {
                cell.textLabel.textColor = UIColor.systemRedColor;
                cell.accessoryType = UITableViewCellAccessoryNone;
            } else {
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            }
            break;
        }
        case IMControlRowKindWarningAction: {
            cell.textLabel.textColor = UIColor.systemOrangeColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        case IMControlRowKindValueAction:
            break;
    }
    return cell;
}

#pragma mark - Table delegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    IMControlRow *row = [self rowAtIndexPath:indexPath];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];

    if (row.kind == IMControlRowKindHeader || row.kind == IMControlRowKindSwitch) {
        [tableView deselectRowAtIndexPath:indexPath animated:NO];
        return;
    }

    if (row.kind == IMControlRowKindChoice) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        [self strategyTapped:row];
        return;
    }

    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch (row.rowTag) {
        case IMControlRowTagLanguage:
            [self presentLanguagePickerFromCell:cell];
            break;
        case IMControlRowTagDiagnostics:
            [self presentDiagnostics];
            break;
        case IMControlRowTagGitHub:
            [self openGitHub];
            break;
        case IMControlRowTagAudioHelp:
            [self showAudioModeHelp];
            break;
        case IMControlRowTagClosePiP:
            [self closePiPTapped];
            break;
        default:
            break;
    }
}

#pragma mark - Rows / state helpers

- (BOOL)strategyAvailable:(IMStrategy)strategy state:(IMState *)state {
    switch (strategy) {
        case IMStrategyAuto: return YES;
        case IMStrategyAppAudio:
        case IMStrategySilentAudio: return state.hasAudioMode;
        case IMStrategyPiP: return state.pipAvailable && state.hasAudioMode;
        case IMStrategyLocation: return state.hasLocationMode && state.locationUsageDeclared;
        case IMStrategyBackgroundTask: return YES;
        case IMStrategyNone: return NO;
    }
    return NO;
}

- (NSString *)subtitleForStrategy:(IMStrategy)strategy state:(IMState *)state {
    switch (strategy) {
        case IMStrategyAuto: return IMLocalized(@"Choose automatically");
        case IMStrategyAppAudio: return IMLocalized(@"Uses app's own playback, which falls back automatically when inactive");
        case IMStrategySilentAudio:
            return state.hasAudioMode ? IMLocalized(@"One silent audio engine") : IMLocalized(@"Needs UIBackgroundModes = audio");
        case IMStrategyPiP: return [self pipSubtitleForState:state];
        case IMStrategyLocation: return [self locationSubtitleForState:state];
        case IMStrategyBackgroundTask: return IMLocalized(@"Time-limited fallback");
        case IMStrategyNone: return @"";
    }
    return @"";
}

- (NSString *)pipSubtitleForState:(IMState *)state {
    if (!state.pipAvailable) return IMLocalized(@"Not supported on this device");
    if (!state.hasAudioMode) return IMLocalized(@"Needs UIBackgroundModes = audio");
    return state.pipEnabled ? IMLocalized(@"Visible PiP window") : IMLocalized(@"Tap to enable a visible PiP window");
}

- (NSString *)locationSubtitleForState:(IMState *)state {
    if (!state.hasLocationMode) return IMLocalized(@"Needs UIBackgroundModes = location");
    if (!state.locationUsageDeclared) return IMLocalized(@"Needs a When-In-Use location usage description");
    if ([IMLocationKeepAlive isDenied]) return IMLocalized(@"Location permission denied.");
    if (![IMLocationKeepAlive isAuthorized]) {
        return IMLocalized(@"Grant location permission in the foreground before using location keepalive.");
    }
    return state.locationEnabled ? IMLocalized(@"Low-power location updates") : IMLocalized(@"Tap to enable and request permission");
}

#pragma mark - Actions

- (void)switchChanged:(UISwitch *)sender {
    IMState *state = IMState.shared;
    if (sender.tag == IMControlRowTagEnableSwitch) {
        [state setEnabled:sender.on];
        [IMKeepAlive.shared reevaluate];
    } else if (sender.tag == IMControlRowTagSuppressSwitch) {
        [state setSuppressLifecycle:sender.on];
        [IMKeepAlive.shared reevaluate];
    }
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)strategyTapped:(IMControlRow *)row {
    IMState *state = IMState.shared;
    IMStrategy strategy = row.strategy;

    if (![self strategyAvailable:strategy state:state]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:IMLocalized(@"Not available")
                                                                       message:row.subtitle
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:IMLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    if (strategy == IMStrategyPiP) {
        [state setPipEnabled:YES];
        [state setPreferredStrategy:strategy];
        [IMKeepAlive.shared reevaluate];
        [self reloadVisibleContent];
        return;
    }

    if (strategy == IMStrategyLocation) {
        [state setLocationEnabled:YES];
        [state setPreferredStrategy:strategy];
        [IMKeepAlive.shared prepareStrategy:IMStrategyLocation];
        [IMKeepAlive.shared reevaluate];
        [self reloadVisibleContent];
        [self presentLocationDeniedAlertIfNeeded];
        return;
    }

    [state setPreferredStrategy:strategy];
    [IMKeepAlive.shared reevaluate];
    [self reloadVisibleContent];
}

- (void)reloadVisibleContent {
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)presentLocationDeniedAlertIfNeeded {
    if (![IMLocationKeepAlive isDenied]) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:IMLocalized(@"Location permission denied.")
                                                                   message:IMLocalized(@"Grant location permission in the foreground before using location keepalive.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:IMLocalized(@"Open settings") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:IMLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentLanguagePickerFromCell:(UITableViewCell *)cell {
    UIAlertController *picker = [UIAlertController alertControllerWithTitle:IMLocalized(@"Language")
                                                                     message:IMLocalized(@"Untranslated text uses English.")
                                                              preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *code in IMLanguageCodes()) {
        NSString *name = IMLanguageName(code);
        if ([code isEqualToString:IMSelectedLanguage()]) name = [@"✓ " stringByAppendingString:name];
        [picker addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            IMSetLanguage(code);
        }]];
    }
    [picker addAction:[UIAlertAction actionWithTitle:IMLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    UIPopoverPresentationController *popover = picker.popoverPresentationController;
    if (popover) {
        popover.sourceView = cell ?: self.view;
        popover.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    }
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)presentDiagnostics {
    IMDiagnosticsSheetViewController *controller = [[IMDiagnosticsSheetViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [self.navigationController pushViewController:controller animated:YES];
}

- (void)openGitHub {
    NSURL *url = [NSURL URLWithString:@"https://github.com/sergealagon/ImmortalizerJailed"];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

- (void)showAudioModeHelp {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:IMLocalized(@"Add background audio mode")
                                                                   message:IMLocalized(@"Unzip the IPA, open Payload/<App>.app/Info.plist, and add UIBackgroundModes with the value audio. Re-zip, then sign normally. The tools/patch-ipa.sh helper does this for you.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:IMLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)closePiPTapped {
    [IMKeepAlive.shared closePictureInPicture];
    [self reloadVisibleContent];
}

@end
