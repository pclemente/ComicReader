//  Copyright (C) 2010-2016 Pierre-Olivier Latour <info@pol-online.net>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <http://www.gnu.org/licenses/>.

#import <pthread.h>

#import "ComicViewController.h"
#import "GridView.h"
#import "Library.h"

@class CRAdaptiveViewportView;

@interface LibraryViewController : UIViewController <UINavigationBarDelegate, UIPopoverPresentationControllerDelegate, UIDocumentPickerDelegate, UIContextMenuInteractionDelegate> {
@private
  GridView* _gridView;
  UINavigationBar* _navigationBar;
  UISegmentedControl* _segmentedControl;
  UIView* _menuView;
  UIButton* _updateButton;
  UIButton* _forceUpdateButton;
  UIButton* _markReadButton;
  UIButton* _markNewButton;
  UISegmentedControl* _serverControl;
  UILabel* _addressLabel;
  UILabel* _infoLabel;
  UILabel* _versionLabel;
  UISwitch* _dimmingSwitch;
  UIButton* _purchaseButton;
  UIButton* _restoreButton;
  
  UIWindow* _window;
  BOOL _launched;
  UIImage* _collectionImage;
  UIImage* _newImage;
  UIImage* _ribbonImage;
  UIImage* _comicImage;
  UIViewController* _menuViewController;
  ComicCollection* _currentCollection;
  Comic* _currentComic;
  UIImageView* _launchView;
#if __DISPLAY_THUMBNAILS_IN_BACKGROUND__
  pthread_mutex_t _displayMutex;
  CFMutableArrayRef _displayQueue;
  CFRunLoopSourceRef _displaySource;
  CFRunLoopRef _displayRunLoop;
  CFMutableDictionaryRef _showBatch;
  CFMutableSetRef _hideBatch;
#if __STORE_THUMBNAILS_IN_DATABASE__
  LibraryConnection* _displayConnection;
#endif
#endif
  NSTimer* _updateTimer;
  UIView* _emptyStateView;
  BOOL _comicPresentationActive;
  BOOL _externalComicPresentationActive;
  BOOL _startupPresentationsPending;
  BOOL _libraryUpdatePromptPending;
  BOOL _releaseNewsDismissed;
  UIView* _whatsNewBanner;
  UIBarButtonItem* _sortBarButtonItem;
  UIBarButtonItem* _compactSortButtonItem;
  UIBarButtonItem* _settingsButtonItem;
  UIBarButtonItem* _plusButtonItem;
  UIBarButtonItem* _cloudButtonItem;
  UIBarButtonItem* _readingListsButtonItem;
  UIBarButtonItem* _browserButtonItem;
  NSURL* _pendingWebComicURL;
  NSUInteger _webComicScanAttempts;
  NSInteger _pendingWebComicPageIndex;
  NSInteger _pendingWebComicPageCount;
  BOOL _pendingWebComicCreatedCopy;
  NSMutableArray* _externalComicURLQueue;
#if TARGET_OS_MACCATALYST
  NSMutableArray* _finderOpenBatches;
  BOOL _finderImportActive;
  BOOL _finderSettingsTransition;
#endif
  NSUInteger _externalComicLibraryScanAttempts;
  BOOL _incomingComicDismissalPending;
  BOOL _dismissPresentedComicForIncomingURL;
  NSMutableSet<NSURL*>* _directOpenTemporaryURLs;
  UIToolbar* _compactToolbar;
  CRAdaptiveViewportView* _adaptiveViewportView;
  BOOL _usingCompactLayout;
  BOOL _adaptiveLayoutConfigured;
  CGFloat _emptyStateLayoutWidth;
  CGFloat _emptyStateLayoutHeight;
}
@property(nonatomic, retain) IBOutlet GridView* gridView;
@property(nonatomic, retain) IBOutlet UINavigationBar* navigationBar;
@property(nonatomic, retain) IBOutlet UISegmentedControl* segmentedControl;
@property(nonatomic, retain) IBOutlet UIView* menuView;
@property(nonatomic, retain) IBOutlet UIButton* updateButton;
@property(nonatomic, retain) IBOutlet UIButton* forceUpdateButton;
@property(nonatomic, retain) IBOutlet UIButton* markReadButton;
@property(nonatomic, retain) IBOutlet UIButton* markNewButton;
@property(nonatomic, retain) IBOutlet UISegmentedControl* serverControl;
@property(nonatomic, retain) IBOutlet UILabel* addressLabel;
@property(nonatomic, retain) IBOutlet UILabel* infoLabel;
@property(nonatomic, retain) IBOutlet UILabel* versionLabel;
@property(nonatomic, retain) IBOutlet UISwitch* dimmingSwitch;
@property(nonatomic, retain) IBOutlet UIButton* purchaseButton;
@property(nonatomic, retain) IBOutlet UIButton* restoreButton;
- (id) initWithWindow:(UIWindow*)window;
- (void) updatePurchase;
- (void) saveState;
+ (NSArray<NSURL*>*)supportedComicURLsFromURLs:(NSArray<NSURL*>*)urls;
- (void)enqueueComicURLsForOpening:(NSArray<NSURL*>*)urls;
- (BOOL)hasPendingFinderOpening;
#if TARGET_OS_MACCATALYST
- (void)enqueueFinderComicURLs:(NSArray<NSURL*>*)urls;
#endif
@end

@interface LibraryViewController (IBActions) <CRExternalComicReaderDelegate>
- (IBAction) resort:(id)sender;
- (IBAction) update:(id)sender;
- (IBAction) forceUpdate:(id)sender;
- (IBAction) updateServer:(id)sender;
- (IBAction) markAllRead:(id)sender;
- (IBAction) markAllNew:(id)sender;
- (IBAction) showLog:(id)sender;
- (IBAction) toggleDimming:(id)sender;
- (IBAction) purchase:(id)sender;
- (IBAction) restore:(id)sender;
- (void)_presentComicDocumentPickerOpeningDirectly:(BOOL)opensComicsDirectly
                                    fromController:(UIViewController*)controller;
@end

@interface LibraryViewController (GridViewDelegate) <GridViewDelegate>
@end

@interface LibraryViewController (LibraryUpdaterDelegate) <LibraryUpdaterDelegate>
@end
