# 声临 · 快手版（ShenglinKuaishou）
# 快手评论区录音转 AI 音色；悬浮球 / 设置页 / 玻璃外观沿用声临·陌陌版。

ARCHS = arm64
TARGET := iphone:clang:latest:15.0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = ShenglinKuaishou

ShenglinKuaishou_FILES = Tweak/Tweak.x \
	Tweak/SLEntry.m \
	Tweak/SLSettingsPanel.m \
	Tweak/SLGlass.m \
	Tweak/SLAlignBox.m \
	Tweak/SLLog.m \
	Tweak/SLPrefs.m \
	Tweak/SLLogViewController.m \
	Tweak/SLWatchOnce.m \
	Tweak/SLProfile.m \
	Tweak/SLBallCommand.m \
	Tweak/SLAPIBackup.m \
	Tweak/SLTrimController.m \
	Tweak/SLPCMTool.m \
	Tweak/SLKSAudioWriter.m \
	Tweak/SLAuditionPanel.m \
	Tweak/SLPipeline.m \
	Tweak/SLAMREncoder.m \
	Tweak/SLVoicePack.m \
	Tweak/SLVoicePackController.m \
	Tweak/SLVoiceImportController.m \
	Tweak/SLTTSComposeController.m \
	Tweak/AWECAUtils.m \
	Tweak/AWECATTSManager.m \
	Tweak/AWECATTSController.m \
	Tweak/AWECATTSVoiceListController.m \
	Tweak/AWECAAPISettingsController.m \
	Tweak/SLFishModelController.m \
	Tweak/AWECAAudioReplacer.m \
	Tweak/AWECARecordEnhance.m \
	Tweak/AWECACommentHeaderButton.m \
	Tweak/AWECADownloadManager.m \
	Tweak/AWECATOSUploader.m

# v0.1.16：版本号直接从 control 抠，不依赖 Theos 的 PACKAGE_VERSION。
# 之前标题栏一直卡在兜底 0.1.11，就是因为 PACKAGE_VERSION 在这条规则求值时还是空的。
SL_CONTROL_VERSION := $(shell sed -n 's/^Version: *//p' $(THEOS_PROJECT_DIR)/control | tr -d '\r\n')
ShenglinKuaishou_CFLAGS = -fobjc-arc '-DSL_VERSION_STR=@"$(SL_CONTROL_VERSION)"'
ShenglinKuaishou_LDFLAGS = -Xlinker -not_for_dyld_shared_cache
ShenglinKuaishou_FRAMEWORKS = UIKit Foundation AVFoundation CoreAudio CoreMedia AudioToolbox UniformTypeIdentifiers SafariServices PhotosUI
ShenglinKuaishou_LIBRARIES = objc

include $(THEOS_MAKE_PATH)/library.mk

# 产物拷到根目录
after-all::
	$(ECHO_NOTHING)cp -f "$(THEOS_OBJ_DIR)/$(LIBRARY_NAME).dylib" "$(THEOS_PROJECT_DIR)/$(LIBRARY_NAME).dylib"$(ECHO_END)
