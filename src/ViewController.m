#import "ViewController.h"
#import "AirPlayServerManager.h"
#import "AirCastDiag.h"

@interface ViewController () <AirPlayServerManagerDelegate> {
    AVSampleBufferDisplayLayer *_displayLayer;
    AVPlayerLayer *_hlsPlayerLayer;
    
    // Idle UI
    UIScrollView *_scrollView;
    UIView *_scrollContainerView;
    UIView *_cardWrapperView;
    
    UIImageView *_airplayIconView;
    UILabel *_titleLabel;
    UILabel *_subtitleLabel;
    
    UIView *_statusBadgeView;
    UIView *_statusDot;
    UILabel *_statusLabel;
    
    UIVisualEffectView *_glassCardView;
    UILabel *_cardHeaderLabel;
    UILabel *_serverNameLabel;
    
    UIView *_networkPillView;
    UILabel *_ipPortLabel;
    
    UILabel *_modeLabel;
    UISegmentedControl *_modeSegment;
    
    UIButton *_changeNameButton;
    UIButton *_toggleServerButton;
    
    // HUD
    UIVisualEffectView *_hudView;
    UILabel *_hudClientLabel;
    UILabel *_hudStatsLabel;
    UIButton *_hudDisconnectButton;
    NSTimer *_hudAutoHideTimer;
    
    // Audio View
    UIView *_audioOnlyView;
    UIImageView *_albumArtImageView;
    UILabel *_audioTitleLabel;
    UILabel *_audioArtistAlbumLabel;
    UILabel *_audioClientLabel;
    
    CGSize _videoSize;
    double _currentFPS;
    
    // Diagnostic overlay (double-tap to toggle)
    UITextView *_diagTextView;
    NSMutableArray<NSString *> *_diagLines;
    BOOL _diagVisible;
    
    NSLayoutConstraint *_cardWidthConstraint;
    NSLayoutConstraint *_containerMinHeightConstraint;
}
@end

@implementation ViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.05 blue:0.07 alpha:1.0];
    
    [self _setupDisplayLayer];
    [self _setupWaitingUI];
    [self _setupMirroringHUD];
    [self _setupAudioOnlyUI];
    [self _setupGestures];
    [self _setupDiagnostics];
    
    // Attach display layer and start server
    AirPlayServerManager *mgr = [AirPlayServerManager sharedManager];
    [mgr attachDisplayLayer:_displayLayer];
    mgr.delegate = self;
    
    [mgr startServerWithName:nil error:nil];
    [self _updateUIForState:mgr.state];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _displayLayer.frame = self.view.bounds;
    _hlsPlayerLayer.frame = self.view.bounds;
    [CATransaction commit];
    
    _scrollView.frame = self.view.bounds;
    _audioOnlyView.frame = self.view.bounds;

    CGFloat viewWidth = self.view.bounds.size.width;
    CGFloat viewHeight = self.view.bounds.size.height;

    CGFloat diagH = MIN(viewHeight * 0.55, 420.0);
    CGFloat diagY = self.view.safeAreaInsets.top + 60.0;
    _diagTextView.frame = CGRectMake(16, diagY, viewWidth - 32.0, diagH);

    BOOL isPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
    
    // 现代 iPhone 屏幕更宽，放宽卡片宽度上限
    CGFloat maxCardWidth = isPad ? 600.0 : 420.0;
    CGFloat targetCardWidth = MIN(viewWidth - (isPad ? 64.0 : 36.0), maxCardWidth);
    if (targetCardWidth < 300.0) targetCardWidth = 300.0;
    _cardWidthConstraint.constant = targetCardWidth;
    
    // HUD layout
    CGFloat maxHudWidth = isPad ? 460.0 : 350.0;
    CGFloat hudWidth = MIN(viewWidth - 32.0, maxHudWidth);
    CGFloat hudHeight = 56.0;
    CGFloat topSafe = self.view.safeAreaInsets.top;
    if (topSafe <= 0) topSafe = 16.0;
    CGFloat hudY = topSafe + 8.0;
    
    _hudView.frame = CGRectMake((viewWidth - hudWidth) / 2.0, hudY, hudWidth, hudHeight);
    _hudView.layer.cornerRadius = hudHeight / 2.0;
    _hudView.layer.masksToBounds = YES;
    
    _hudClientLabel.frame = CGRectMake(20, 9, hudWidth - 70, 20);
    _hudStatsLabel.frame = CGRectMake(20, 29, hudWidth - 70, 18);
    _hudDisconnectButton.frame = CGRectMake(hudWidth - 48, (hudHeight - 34) / 2.0, 34, 34);
    
    // Match container minimum height to safe area
    CGFloat safeHeight = viewHeight - self.view.safeAreaInsets.top - self.view.safeAreaInsets.bottom;
    if (safeHeight > 0) {
        _containerMinHeightConstraint.constant = safeHeight;
    }
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> _Nonnull context) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self->_displayLayer.frame = CGRectMake(0, 0, size.width, size.height);
        [CATransaction commit];
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    } completion:nil];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (BOOL)prefersStatusBarHidden {
    return ([AirPlayServerManager sharedManager].state == AirPlayServerStateConnectedMirroring);
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

#pragma mark - UI Setup

- (void)_setupDisplayLayer {
    _displayLayer = [[AVSampleBufferDisplayLayer alloc] init];
    _displayLayer.frame = self.view.bounds;
    _displayLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    [self.view.layer addSublayer:_displayLayer];
}

- (void)_setupWaitingUI {
    _scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _scrollView.backgroundColor = [UIColor clearColor];
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.showsVerticalScrollIndicator = NO;
    _scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAlways;
    [self.view addSubview:_scrollView];
    
    _scrollContainerView = [[UIView alloc] init];
    _scrollContainerView.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:_scrollContainerView];
    
    _cardWrapperView = [[UIView alloc] init];
    _cardWrapperView.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollContainerView addSubview:_cardWrapperView];
    
    BOOL isPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
    CGFloat iconSize = isPad ? 96.0 : 76.0;
    
    _airplayIconView = [[UIImageView alloc] init];
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:iconSize weight:UIImageSymbolWeightRegular];
        _airplayIconView.image = [UIImage systemImageNamed:@"airplayvideo" withConfiguration:symCfg];
    }
    _airplayIconView.tintColor = [UIColor colorWithRed:0.20 green:0.60 blue:1.0 alpha:1.0];
    _airplayIconView.contentMode = UIViewContentModeScaleAspectFit;
    _airplayIconView.translatesAutoresizingMaskIntoConstraints = NO;
    [_cardWrapperView addSubview:_airplayIconView];
    
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pulse.duration = 2.0;
    pulse.fromValue = @(1.0);
    pulse.toValue = @(1.05);
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [_airplayIconView.layer addAnimation:pulse forKey:@"pulse"];
    
    _titleLabel = [[UILabel alloc] init];
    _titleLabel.text = @"AirCast";
    _titleLabel.textColor = [UIColor whiteColor];
    _titleLabel.font = [UIFont systemFontOfSize:isPad ? 38.0 : 32.0 weight:UIFontWeightBold];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_cardWrapperView addSubview:_titleLabel];
    
    _subtitleLabel = [[UILabel alloc] init];
    _subtitleLabel.text = NSLocalizedString(@"Mac・iPhone・iPadからミラーリングや音楽を受信できます", nil);
    _subtitleLabel.textColor = [UIColor colorWithRed:0.65 green:0.72 blue:0.82 alpha:1.0];
    _subtitleLabel.font = [UIFont systemFontOfSize:isPad ? 18.0 : 15.0 weight:UIFontWeightRegular];
    _subtitleLabel.textAlignment = NSTextAlignmentCenter;
    _subtitleLabel.numberOfLines = 0;
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_cardWrapperView addSubview:_subtitleLabel];
    
    _statusBadgeView = [[UIView alloc] init];
    _statusBadgeView.backgroundColor = [UIColor colorWithRed:0.10 green:0.22 blue:0.15 alpha:0.9];
    _statusBadgeView.layer.cornerRadius = 17.0;
    _statusBadgeView.layer.borderWidth = 1.0;
    _statusBadgeView.layer.borderColor = [UIColor colorWithRed:0.22 green:0.80 blue:0.38 alpha:0.5].CGColor;
    _statusBadgeView.translatesAutoresizingMaskIntoConstraints = NO;
    [_cardWrapperView addSubview:_statusBadgeView];
    
    _statusDot = [[UIView alloc] init];
    _statusDot.backgroundColor = [UIColor colorWithRed:0.22 green:0.88 blue:0.42 alpha:1.0];
    _statusDot.layer.cornerRadius = 5.0;
    _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    [_statusBadgeView addSubview:_statusDot];
    
    _statusLabel = [[UILabel alloc] init];
    _statusLabel.text = NSLocalizedString(@"接続待機中 (AirPlay利用可能)", nil);
    _statusLabel.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:1.0];
    _statusLabel.font = [UIFont systemFontOfSize:isPad ? 16.0 : 14.0 weight:UIFontWeightBold];
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_statusBadgeView addSubview:_statusLabel];
    
    UIBlurEffect *blurEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    _glassCardView = [[UIVisualEffectView alloc] initWithEffect:blurEffect];
    _glassCardView.layer.cornerRadius = 28.0;
    _glassCardView.layer.masksToBounds = YES;
    _glassCardView.layer.borderWidth = 1.2;
    _glassCardView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    _glassCardView.translatesAutoresizingMaskIntoConstraints = NO;
    [_cardWrapperView addSubview:_glassCardView];
    
    UIView *card = _glassCardView.contentView;
    
    _cardHeaderLabel = [[UILabel alloc] init];
    _cardHeaderLabel.text = NSLocalizedString(@"AIRPLAY 接続先デバイス名", nil);
    _cardHeaderLabel.textColor = [UIColor colorWithRed:0.45 green:0.65 blue:1.0 alpha:1.0];
    _cardHeaderLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
    _cardHeaderLabel.textAlignment = NSTextAlignmentCenter;
    _cardHeaderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_cardHeaderLabel];
    
    _serverNameLabel = [[UILabel alloc] init];
    _serverNameLabel.textColor = [UIColor whiteColor];
    _serverNameLabel.font = [UIFont systemFontOfSize:isPad ? 30.0 : 24.0 weight:UIFontWeightHeavy];
    _serverNameLabel.textAlignment = NSTextAlignmentCenter;
    _serverNameLabel.numberOfLines = 2;
    _serverNameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_serverNameLabel];
    
    _networkPillView = [[UIView alloc] init];
    _networkPillView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    _networkPillView.layer.cornerRadius = 14.0;
    _networkPillView.layer.borderWidth = 1.0;
    _networkPillView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.1].CGColor;
    _networkPillView.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_networkPillView];
    
    _ipPortLabel = [[UILabel alloc] init];
    _ipPortLabel.textColor = [UIColor colorWithRed:0.80 green:0.85 blue:0.95 alpha:1.0];
    _ipPortLabel.font = [UIFont monospacedDigitSystemFontOfSize:isPad ? 17.0 : 14.5 weight:UIFontWeightMedium];
    _ipPortLabel.textAlignment = NSTextAlignmentCenter;
    _ipPortLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_networkPillView addSubview:_ipPortLabel];
    
    // 接收模式：画面+声音 / 仅画面
    _modeLabel = [[UILabel alloc] init];
    _modeLabel.text = NSLocalizedString(@"受信モード", nil);
    _modeLabel.textColor = [UIColor colorWithRed:0.45 green:0.65 blue:1.0 alpha:1.0];
    _modeLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
    _modeLabel.textAlignment = NSTextAlignmentCenter;
    _modeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_modeLabel];
    
    _modeSegment = [[UISegmentedControl alloc] initWithItems:@[
        NSLocalizedString(@"画面＋音声", nil),
        NSLocalizedString(@"画面のみ", nil)
    ]];
    if (@available(iOS 13.0, *)) {
        _modeSegment.selectedSegmentTintColor = [UIColor colorWithRed:0.18 green:0.48 blue:1.0 alpha:1.0];
    } else {
        _modeSegment.tintColor = [UIColor colorWithRed:0.18 green:0.48 blue:1.0 alpha:1.0];
    }
    _modeSegment.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    [_modeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont systemFontOfSize:isPad ? 16.0 : 14.0 weight:UIFontWeightSemibold]} forState:UIControlStateNormal];
    [_modeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont systemFontOfSize:isPad ? 16.0 : 14.0 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    AirPlayReceiveMode initialMode = [AirPlayServerManager sharedManager].receiveMode;
    _modeSegment.selectedSegmentIndex = (initialMode == AirPlayReceiveModeVideoOnly) ? 1 : 0;
    [_modeSegment addTarget:self action:@selector(_onModeChanged:) forControlEvents:UIControlEventValueChanged];
    _modeSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_modeSegment];
    
    _changeNameButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_changeNameButton setTitle:NSLocalizedString(@"デバイス名を変更", nil) forState:UIControlStateNormal];
    _changeNameButton.titleLabel.font = [UIFont systemFontOfSize:isPad ? 18.0 : 16.0 weight:UIFontWeightBold];
    _changeNameButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    _changeNameButton.tintColor = [UIColor whiteColor];
    _changeNameButton.layer.cornerRadius = 16.0;
    _changeNameButton.layer.borderWidth = 1.0;
    _changeNameButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.2].CGColor;
    [_changeNameButton addTarget:self action:@selector(_onChangeNameTapped) forControlEvents:UIControlEventTouchUpInside];
    _changeNameButton.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_changeNameButton];
    
    _toggleServerButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_toggleServerButton setTitle:NSLocalizedString(@"サーバー再起動", nil) forState:UIControlStateNormal];
    _toggleServerButton.titleLabel.font = [UIFont systemFontOfSize:isPad ? 18.0 : 16.0 weight:UIFontWeightBold];
    _toggleServerButton.backgroundColor = [UIColor colorWithRed:0.18 green:0.48 blue:1.0 alpha:1.0];
    _toggleServerButton.tintColor = [UIColor whiteColor];
    _toggleServerButton.layer.cornerRadius = 16.0;
    [_toggleServerButton addTarget:self action:@selector(_onToggleServerTapped) forControlEvents:UIControlEventTouchUpInside];
    _toggleServerButton.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_toggleServerButton];
    
    _cardWidthConstraint = [_glassCardView.widthAnchor constraintEqualToConstant:420.0];
    _containerMinHeightConstraint = [_scrollContainerView.heightAnchor constraintGreaterThanOrEqualToConstant:600.0];
    _containerMinHeightConstraint.priority = UILayoutPriorityDefaultHigh;
    
    [NSLayoutConstraint activateConstraints:@[
        [_scrollContainerView.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
        [_scrollContainerView.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
        [_scrollContainerView.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
        [_scrollContainerView.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
        [_scrollContainerView.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],
        _containerMinHeightConstraint,
        // 滚动容器跟随卡片实际高度撑开，避免底部按钮被裁切
        [_scrollContainerView.heightAnchor constraintGreaterThanOrEqualToAnchor:_cardWrapperView.heightAnchor constant:32.0],
        
        [_cardWrapperView.centerXAnchor constraintEqualToAnchor:_scrollContainerView.centerXAnchor],
        [_cardWrapperView.topAnchor constraintGreaterThanOrEqualToAnchor:_scrollContainerView.topAnchor constant:16.0],
        [_cardWrapperView.bottomAnchor constraintLessThanOrEqualToAnchor:_scrollContainerView.bottomAnchor constant:-16.0],
        [_cardWrapperView.leadingAnchor constraintGreaterThanOrEqualToAnchor:_scrollContainerView.leadingAnchor constant:16.0],
        [_cardWrapperView.trailingAnchor constraintLessThanOrEqualToAnchor:_scrollContainerView.trailingAnchor constant:-16.0],
        
        [_airplayIconView.centerXAnchor constraintEqualToAnchor:_cardWrapperView.centerXAnchor],
        [_airplayIconView.topAnchor constraintEqualToAnchor:_cardWrapperView.topAnchor],
        [_airplayIconView.widthAnchor constraintEqualToConstant:iconSize],
        [_airplayIconView.heightAnchor constraintEqualToConstant:iconSize],
        
        [_titleLabel.topAnchor constraintEqualToAnchor:_airplayIconView.bottomAnchor constant:12.0],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:_cardWrapperView.leadingAnchor],
        [_titleLabel.trailingAnchor constraintEqualToAnchor:_cardWrapperView.trailingAnchor],
        
        [_subtitleLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:6.0],
        [_subtitleLabel.leadingAnchor constraintEqualToAnchor:_cardWrapperView.leadingAnchor],
        [_subtitleLabel.trailingAnchor constraintEqualToAnchor:_cardWrapperView.trailingAnchor],
        
        [_statusBadgeView.topAnchor constraintEqualToAnchor:_subtitleLabel.bottomAnchor constant:12.0],
        [_statusBadgeView.centerXAnchor constraintEqualToAnchor:_cardWrapperView.centerXAnchor],
        [_statusBadgeView.heightAnchor constraintEqualToConstant:34.0],
        
        [_statusDot.leadingAnchor constraintEqualToAnchor:_statusBadgeView.leadingAnchor constant:14.0],
        [_statusDot.centerYAnchor constraintEqualToAnchor:_statusBadgeView.centerYAnchor],
        [_statusDot.widthAnchor constraintEqualToConstant:10.0],
        [_statusDot.heightAnchor constraintEqualToConstant:10.0],
        
        [_statusLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:8.0],
        [_statusLabel.trailingAnchor constraintEqualToAnchor:_statusBadgeView.trailingAnchor constant:-14.0],
        [_statusLabel.centerYAnchor constraintEqualToAnchor:_statusBadgeView.centerYAnchor],
        
        [_glassCardView.topAnchor constraintEqualToAnchor:_statusBadgeView.bottomAnchor constant:16.0],
        [_glassCardView.centerXAnchor constraintEqualToAnchor:_cardWrapperView.centerXAnchor],
        _cardWidthConstraint,
        [_glassCardView.bottomAnchor constraintEqualToAnchor:_cardWrapperView.bottomAnchor],
        
        [_cardHeaderLabel.topAnchor constraintEqualToAnchor:card.topAnchor constant:18.0],
        [_cardHeaderLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [_cardHeaderLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],
        
        [_serverNameLabel.topAnchor constraintEqualToAnchor:_cardHeaderLabel.bottomAnchor constant:6.0],
        [_serverNameLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20.0],
        [_serverNameLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20.0],
        
        [_networkPillView.topAnchor constraintEqualToAnchor:_serverNameLabel.bottomAnchor constant:10.0],
        [_networkPillView.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [_networkPillView.heightAnchor constraintEqualToConstant:36.0],
        
        [_ipPortLabel.leadingAnchor constraintEqualToAnchor:_networkPillView.leadingAnchor constant:16.0],
        [_ipPortLabel.trailingAnchor constraintEqualToAnchor:_networkPillView.trailingAnchor constant:-16.0],
        [_ipPortLabel.centerYAnchor constraintEqualToAnchor:_networkPillView.centerYAnchor],
        
        [_modeLabel.topAnchor constraintEqualToAnchor:_networkPillView.bottomAnchor constant:10.0],
        [_modeLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [_modeLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],
        
        [_modeSegment.topAnchor constraintEqualToAnchor:_modeLabel.bottomAnchor constant:5.0],
        [_modeSegment.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:22.0],
        [_modeSegment.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-22.0],
        [_modeSegment.heightAnchor constraintEqualToConstant:30.0],
        
        [_changeNameButton.topAnchor constraintEqualToAnchor:_modeSegment.bottomAnchor constant:10.0],
        [_changeNameButton.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:22.0],
        [_changeNameButton.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-22.0],
        [_changeNameButton.heightAnchor constraintEqualToConstant:isPad ? 52.0 : 48.0],
        
        [_toggleServerButton.topAnchor constraintEqualToAnchor:_changeNameButton.bottomAnchor constant:10.0],
        [_toggleServerButton.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:22.0],
        [_toggleServerButton.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-22.0],
        [_toggleServerButton.heightAnchor constraintEqualToConstant:isPad ? 52.0 : 48.0],
        [_toggleServerButton.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20.0]
    ]];
    
    // 低优先级垂直居中：内容不足一屏时居中显示，超出时让位于滚动，绝不裁切底部
    NSLayoutConstraint *centerY = [_cardWrapperView.centerYAnchor constraintEqualToAnchor:_scrollContainerView.centerYAnchor];
    centerY.priority = UILayoutPriorityDefaultLow;
    [NSLayoutConstraint activateConstraints:@[centerY]];
}

- (void)_setupMirroringHUD {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    _hudView = [[UIVisualEffectView alloc] initWithEffect:blur];
    _hudView.alpha = 0.0;
    _hudView.layer.borderWidth = 1.0;
    _hudView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
    [self.view addSubview:_hudView];
    
    UIView *content = _hudView.contentView;
    
    _hudClientLabel = [[UILabel alloc] init];
    _hudClientLabel.textColor = [UIColor whiteColor];
    _hudClientLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightBold];
    [content addSubview:_hudClientLabel];
    
    _hudStatsLabel = [[UILabel alloc] init];
    _hudStatsLabel.textColor = [UIColor colorWithRed:0.35 green:0.85 blue:0.55 alpha:1.0];
    _hudStatsLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightMedium];
    [content addSubview:_hudStatsLabel];
    
    _hudDisconnectButton = [UIButton buttonWithType:UIButtonTypeSystem];
    if (@available(iOS 13.0, *)) {
        [_hudDisconnectButton setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    } else {
        [_hudDisconnectButton setTitle:@"×" forState:UIControlStateNormal];
    }
    _hudDisconnectButton.tintColor = [UIColor colorWithRed:1.0 green:0.3 blue:0.3 alpha:1.0];
    [_hudDisconnectButton addTarget:self action:@selector(_onDisconnectTapped) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:_hudDisconnectButton];
}

- (void)_setupAudioOnlyUI {
    _audioOnlyView = [[UIView alloc] initWithFrame:self.view.bounds];
    _audioOnlyView.backgroundColor = [UIColor colorWithRed:0.04 green:0.05 blue:0.07 alpha:0.95];
    _audioOnlyView.hidden = YES;
    [self.view addSubview:_audioOnlyView];
    
    BOOL isPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
    CGFloat artSize = isPad ? 320.0 : 220.0;
    
    _albumArtImageView = [[UIImageView alloc] init];
    _albumArtImageView.contentMode = UIViewContentModeScaleAspectFit;
    _albumArtImageView.layer.cornerRadius = 20.0;
    _albumArtImageView.layer.masksToBounds = YES;
    _albumArtImageView.backgroundColor = [UIColor colorWithWhite:0.1 alpha:1.0];
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:64.0 weight:UIImageSymbolWeightLight];
        _albumArtImageView.image = [UIImage systemImageNamed:@"music.note" withConfiguration:cfg];
        _albumArtImageView.tintColor = [UIColor colorWithWhite:0.4 alpha:1.0];
    }
    _albumArtImageView.translatesAutoresizingMaskIntoConstraints = NO;
    [_audioOnlyView addSubview:_albumArtImageView];
    
    _audioTitleLabel = [[UILabel alloc] init];
    _audioTitleLabel.text = NSLocalizedString(@"オーディオ受信中", nil);
    _audioTitleLabel.textColor = [UIColor whiteColor];
    _audioTitleLabel.font = [UIFont systemFontOfSize:isPad ? 26.0 : 20.0 weight:UIFontWeightBold];
    _audioTitleLabel.textAlignment = NSTextAlignmentCenter;
    _audioTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_audioOnlyView addSubview:_audioTitleLabel];
    
    _audioArtistAlbumLabel = [[UILabel alloc] init];
    _audioArtistAlbumLabel.text = NSLocalizedString(@"高音質 44.1kHz • 低遅延ストリーミング", nil);
    _audioArtistAlbumLabel.textColor = [UIColor colorWithWhite:0.7 alpha:1.0];
    _audioArtistAlbumLabel.font = [UIFont systemFontOfSize:isPad ? 16.0 : 14.0 weight:UIFontWeightRegular];
    _audioArtistAlbumLabel.textAlignment = NSTextAlignmentCenter;
    _audioArtistAlbumLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_audioOnlyView addSubview:_audioArtistAlbumLabel];
    
    _audioClientLabel = [[UILabel alloc] init];
    _audioClientLabel.textColor = [UIColor colorWithRed:0.20 green:0.60 blue:1.0 alpha:1.0];
    _audioClientLabel.font = [UIFont systemFontOfSize:isPad ? 14.0 : 12.0 weight:UIFontWeightSemibold];
    _audioClientLabel.textAlignment = NSTextAlignmentCenter;
    _audioClientLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_audioOnlyView addSubview:_audioClientLabel];
    
    [NSLayoutConstraint activateConstraints:@[
        [_albumArtImageView.centerXAnchor constraintEqualToAnchor:_audioOnlyView.centerXAnchor],
        [_albumArtImageView.centerYAnchor constraintEqualToAnchor:_audioOnlyView.centerYAnchor constant:-40.0],
        [_albumArtImageView.widthAnchor constraintEqualToConstant:artSize],
        [_albumArtImageView.heightAnchor constraintEqualToConstant:artSize],
        
        [_audioTitleLabel.topAnchor constraintEqualToAnchor:_albumArtImageView.bottomAnchor constant:24.0],
        [_audioTitleLabel.leadingAnchor constraintEqualToAnchor:_audioOnlyView.leadingAnchor constant:24.0],
        [_audioTitleLabel.trailingAnchor constraintEqualToAnchor:_audioOnlyView.trailingAnchor constant:-24.0],
        
        [_audioArtistAlbumLabel.topAnchor constraintEqualToAnchor:_audioTitleLabel.bottomAnchor constant:8.0],
        [_audioArtistAlbumLabel.leadingAnchor constraintEqualToAnchor:_audioOnlyView.leadingAnchor constant:24.0],
        [_audioArtistAlbumLabel.trailingAnchor constraintEqualToAnchor:_audioOnlyView.trailingAnchor constant:-24.0],
        
        [_audioClientLabel.topAnchor constraintEqualToAnchor:_audioArtistAlbumLabel.bottomAnchor constant:8.0],
        [_audioClientLabel.leadingAnchor constraintEqualToAnchor:_audioOnlyView.leadingAnchor constant:24.0],
        [_audioClientLabel.trailingAnchor constraintEqualToAnchor:_audioOnlyView.trailingAnchor constant:-24.0]
    ]];
}

- (void)_setupGestures {
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(_onViewTapped:)];
    [self.view addGestureRecognizer:tap];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(_onDoubleTapped:)];
    doubleTap.numberOfTapsRequired = 2;
    [tap requireGestureRecognizerToFail:doubleTap];
    [self.view addGestureRecognizer:doubleTap];

    // Three-finger tap: layer self-test (bright test layer using the same z-order as HLS video).
    UITapGestureRecognizer *triple = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(_onTripleTapped:)];
    triple.numberOfTapsRequired = 1;
    triple.numberOfTouchesRequired = 3;
    [self.view addGestureRecognizer:triple];
}

- (void)_setupDiagnostics {
    _diagLines = [NSMutableArray array];

    _diagTextView = [[UITextView alloc] initWithFrame:CGRectZero];
    _diagTextView.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
    _diagTextView.textColor = [UIColor colorWithRed:0.35 green:1.0 blue:0.45 alpha:1.0];
    _diagTextView.font = [UIFont fontWithName:@"Menlo" size:11.0] ?: [UIFont systemFontOfSize:11.0];
    _diagTextView.editable = NO;
    _diagTextView.selectable = NO;
    // Visible by default so diagnostics can be captured without any gesture.
    _diagTextView.hidden = NO;
    _diagTextView.layer.cornerRadius = 8.0;
    _diagTextView.textContainerInset = UIEdgeInsetsMake(8, 8, 8, 8);
    [self.view addSubview:_diagTextView];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_onDiagNotification:)
                                                 name:kAirCastDiagNotification
                                               object:nil];

    AirCastDiag(@"[diag] === AirCast DIAG BUILD ready ===");
    AirCastDiag(@"[diag] start server, then cast from OpminiScreen");
}

- (void)_onDiagNotification:(NSNotification *)note {
    NSString *line = note.userInfo[@"line"];
    if (!line) return;
    [_diagLines addObject:line];
    if (_diagLines.count > 200) {
        [_diagLines removeObjectsInRange:NSMakeRange(0, _diagLines.count - 200)];
    }
    _diagTextView.text = [_diagLines componentsJoinedByString:@"\n"];
    CGPoint bottom = CGPointMake(0, _diagTextView.contentSize.height - _diagTextView.bounds.size.height);
    if (bottom.y > 0) [_diagTextView setContentOffset:bottom animated:NO];
}

- (void)_onDoubleTapped:(UITapGestureRecognizer *)gesture {
    _diagVisible = !_diagVisible;
    _diagTextView.hidden = !_diagVisible;
    if (_diagVisible) {
        [self.view bringSubviewToFront:_diagTextView];
    }
}

- (void)_onTripleTapped:(UITapGestureRecognizer *)gesture {
    // Self-test: a bright layer inserted with the exact same z-order used for
    // HLS playback. If this is visible, layering works and the problem is the
    // playback/URL path. If not, the video layer is being covered or detached.
    CALayer *test = [CALayer layer];
    test.frame = CGRectInset(self.view.bounds, 40, 120);
    test.backgroundColor = [UIColor colorWithRed:1.0 green:0.15 blue:0.15 alpha:1.0].CGColor;
    test.borderColor = [UIColor whiteColor].CGColor;
    test.borderWidth = 4.0;
    test.zPosition = 1000;
    [self.view.layer addSublayer:test];

    AirCastDiag(@"[selftest] red layer added frame=%@ z=1000",
                NSStringFromCGRect(test.frame));
    // Hide idle UI so the test layer is unobstructed, exactly like HLS mode.
    _scrollView.hidden = YES;
    _audioOnlyView.hidden = YES;
    _diagTextView.hidden = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [test removeFromSuperlayer];
        _diagTextView.hidden = NO;
        AirCastDiag(@"[selftest] red layer removed after 8s");
    });
}

#pragma mark - UI State Management

- (void)_updateUIForState:(AirPlayServerState)state {
    AirPlayServerManager *mgr = [AirPlayServerManager sharedManager];
    _serverNameLabel.text = mgr.serverName;
    _ipPortLabel.text = [NSString stringWithFormat:@"IP: %@   Port: %u", mgr.localIPAddress, mgr.serverPort];
    
    switch (state) {
        case AirPlayServerStateStopped:
            _scrollView.hidden = NO;
            _audioOnlyView.hidden = YES;
            _statusDot.backgroundColor = [UIColor colorWithRed:0.8 green:0.2 blue:0.2 alpha:1.0];
            _statusBadgeView.backgroundColor = [UIColor colorWithRed:0.25 green:0.1 blue:0.1 alpha:0.9];
            _statusBadgeView.layer.borderColor = [UIColor colorWithRed:0.8 green:0.2 blue:0.2 alpha:0.4].CGColor;
            _statusLabel.text = NSLocalizedString(@"サーバー停止中", nil);
            _statusLabel.textColor = [UIColor colorWithRed:1.0 green:0.4 blue:0.4 alpha:1.0];
            [_toggleServerButton setTitle:NSLocalizedString(@"サーバーを起動", nil) forState:UIControlStateNormal];
            _toggleServerButton.backgroundColor = [UIColor colorWithRed:0.18 green:0.75 blue:0.35 alpha:1.0];
            [self _hideHUDAnimated:YES];
            break;
            
        case AirPlayServerStateAdvertising:
            _scrollView.hidden = NO;
            _audioOnlyView.hidden = YES;
            _statusDot.backgroundColor = [UIColor colorWithRed:0.22 green:0.88 blue:0.42 alpha:1.0];
            _statusBadgeView.backgroundColor = [UIColor colorWithRed:0.10 green:0.22 blue:0.15 alpha:0.9];
            _statusBadgeView.layer.borderColor = [UIColor colorWithRed:0.22 green:0.80 blue:0.38 alpha:0.5].CGColor;
            _statusLabel.text = NSLocalizedString(@"接続待機中 (AirPlay利用可能)", nil);
            _statusLabel.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:1.0];
            [_toggleServerButton setTitle:NSLocalizedString(@"サーバー再起動", nil) forState:UIControlStateNormal];
            _toggleServerButton.backgroundColor = [UIColor colorWithRed:0.18 green:0.48 blue:1.0 alpha:1.0];
            [self _hideHUDAnimated:YES];
            break;
            
        case AirPlayServerStateConnectedMirroring:
            _scrollView.hidden = YES;
            _audioOnlyView.hidden = YES;
            _hudClientLabel.text = [NSString stringWithFormat:@"%@", mgr.connectedClientName ?: NSLocalizedString(@"接続デバイス", nil)];
            [self _updateHUDStats];
            [self _showHUDAnimated:YES];
            [self _scheduleHUDAutoHide];
            break;
            
        case AirPlayServerStateConnectedAudioOnly:
            _scrollView.hidden = YES;
            _audioOnlyView.hidden = NO;
            _audioClientLabel.text = [NSString stringWithFormat:NSLocalizedString(@"接続元: %@", nil), mgr.connectedClientName ?: @"Apple Device"];
            [self _hideHUDAnimated:YES];
            break;
            
        case AirPlayServerStateError:
            _scrollView.hidden = NO;
            _audioOnlyView.hidden = YES;
            _statusDot.backgroundColor = [UIColor colorWithRed:0.95 green:0.6 blue:0.1 alpha:1.0];
            _statusBadgeView.backgroundColor = [UIColor colorWithRed:0.25 green:0.18 blue:0.05 alpha:0.9];
            _statusBadgeView.layer.borderColor = [UIColor colorWithRed:0.95 green:0.6 blue:0.1 alpha:0.4].CGColor;
            _statusLabel.text = NSLocalizedString(@"エラーが発生しました", nil);
            _statusLabel.textColor = [UIColor colorWithRed:1.0 green:0.7 blue:0.2 alpha:1.0];
            [_toggleServerButton setTitle:NSLocalizedString(@"再試行", nil) forState:UIControlStateNormal];
            [self _hideHUDAnimated:YES];
            break;
    }
    
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)_updateHUDStats {
    if (_videoSize.width > 0 && _videoSize.height > 0) {
        _hudStatsLabel.text = [NSString stringWithFormat:@"%.0f×%.0f • %.0f fps", _videoSize.width, _videoSize.height, _currentFPS];
    } else {
        _hudStatsLabel.text = [NSString stringWithFormat:@"%.0f fps", _currentFPS];
    }
}

- (void)_showHUDAnimated:(BOOL)animated {
    if (animated) {
        [UIView animateWithDuration:0.25 animations:^{
            self->_hudView.alpha = 1.0;
        }];
    } else {
        _hudView.alpha = 1.0;
    }
}

- (void)_hideHUDAnimated:(BOOL)animated {
    [_hudAutoHideTimer invalidate];
    _hudAutoHideTimer = nil;
    if (animated) {
        [UIView animateWithDuration:0.25 animations:^{
            self->_hudView.alpha = 0.0;
        }];
    } else {
        _hudView.alpha = 0.0;
    }
}

- (void)_scheduleHUDAutoHide {
    [_hudAutoHideTimer invalidate];
    _hudAutoHideTimer = [NSTimer scheduledTimerWithTimeInterval:3.5 target:self selector:@selector(_onHUDTimerFired) userInfo:nil repeats:NO];
}

- (void)_onHUDTimerFired {
    if ([AirPlayServerManager sharedManager].state == AirPlayServerStateConnectedMirroring) {
        [self _hideHUDAnimated:YES];
    }
}

#pragma mark - User Actions

- (void)_onViewTapped:(UITapGestureRecognizer *)gesture {
    if ([AirPlayServerManager sharedManager].state == AirPlayServerStateConnectedMirroring) {
        if (_hudView.alpha < 0.5) {
            [self _showHUDAnimated:YES];
            [self _scheduleHUDAutoHide];
        } else {
            [self _hideHUDAnimated:YES];
        }
    }
}

- (void)_onDisconnectTapped {
    [[AirPlayServerManager sharedManager] restartServer];
}

- (void)_onModeChanged:(UISegmentedControl *)segment {
    AirPlayReceiveMode mode = (segment.selectedSegmentIndex == 1) ? AirPlayReceiveModeVideoOnly : AirPlayReceiveModeAudioVideo;
    [[AirPlayServerManager sharedManager] setReceiveMode:mode];
}

- (void)_onChangeNameTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"AirPlay受信機名の変更", nil)
                                                                   message:NSLocalizedString(@"接続元端末に表示される名前を設定します", nil)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    
    [alert addTextFieldWithConfigurationHandler:^(UITextField * _Nonnull textField) {
        textField.text = [AirPlayServerManager sharedManager].serverName;
        textField.placeholder = [UIDevice currentDevice].name;
    }];
    
    UIAlertAction *okAction = [UIAlertAction actionWithTitle:NSLocalizedString(@"保存して再起動", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        NSString *newName = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (newName.length == 0) {
            newName = [UIDevice currentDevice].name;
        }
        [[AirPlayServerManager sharedManager] startServerWithName:newName error:nil];
        [self _updateUIForState:[AirPlayServerManager sharedManager].state];
    }];
    
    UIAlertAction *cancelAction = [UIAlertAction actionWithTitle:NSLocalizedString(@"キャンセル", nil) style:UIAlertActionStyleCancel handler:nil];
    
    [alert addAction:okAction];
    [alert addAction:cancelAction];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)_onToggleServerTapped {
    AirPlayServerManager *mgr = [AirPlayServerManager sharedManager];
    if (mgr.isRunning) {
        [mgr restartServer];
    } else {
        [mgr startServerWithName:nil error:nil];
    }
    [self _updateUIForState:mgr.state];
}

#pragma mark - AirPlayServerManagerDelegate

- (void)airPlayServerStateDidChange:(AirPlayServerState)state {
    [self _updateUIForState:state];
}

- (void)airPlayServerDidConnectClientName:(NSString *)clientName model:(NSString *)model deviceId:(NSString *)deviceId {
    [self _updateUIForState:[AirPlayServerManager sharedManager].state];
}

- (void)airPlayServerDidDisconnect {
    _videoSize = CGSizeZero;
    _currentFPS = 0.0;
    [self _updateUIForState:[AirPlayServerManager sharedManager].state];
}

- (void)airPlayServerDidUpdateResolution:(CGSize)resolution {
    _videoSize = resolution;
    [self _updateHUDStats];
}

- (void)airPlayServerDidUpdateBitrate:(double)kbps fps:(double)fps {
    _currentFPS = fps;
    [self _updateHUDStats];
}

- (void)airPlayServerDidReceiveMetadata:(NSDictionary<NSString *,id> *)metadata {
    if (metadata[@"title"]) {
        _audioTitleLabel.text = metadata[@"title"];
    }
    if (metadata[@"artist"] || metadata[@"album"]) {
        NSString *artist = metadata[@"artist"] ?: @"";
        NSString *album = metadata[@"album"] ?: @"";
        _audioArtistAlbumLabel.text = [NSString stringWithFormat:@"%@ • %@", artist, album];
    }
    if (metadata[@"coverart"] && [metadata[@"coverart"] isKindOfClass:[UIImage class]]) {
        _albumArtImageView.image = (UIImage *)metadata[@"coverart"];
    }
}

- (void)airPlayServerDidStartHLSPlaybackWithPlayerLayer:(AVPlayerLayer *)playerLayer {
    if (_hlsPlayerLayer == playerLayer) return;

    [_hlsPlayerLayer removeFromSuperlayer];
    _hlsPlayerLayer = playerLayer;
    playerLayer.frame = self.view.bounds;

    // Put the video on top of every sublayer (idle UI views are CALayers too and
    // were added after _displayLayer, so insertSublayer:above: left them covering it).
    playerLayer.zPosition = 10;
    [self.view.layer addSublayer:playerLayer];
    _diagTextView.layer.zPosition = 100;
    _hudView.layer.zPosition = 50;

    _scrollView.hidden = YES;
    _audioOnlyView.hidden = YES;

    AirCastDiag(@"[ui] HLS layer added frame=%@ z=%.0f scrollHidden=%@",
                NSStringFromCGRect(playerLayer.frame), playerLayer.zPosition,
                _scrollView.hidden ? @"Y" : @"N");
}

- (void)airPlayServerDidStopHLSPlayback {
    [_hlsPlayerLayer removeFromSuperlayer];
    _hlsPlayerLayer = nil;
}

@end
