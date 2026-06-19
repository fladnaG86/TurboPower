# TurboPower build — no Xcode project needed, uses swiftc directly.
SWIFTC  := swiftc
BUILD   := build
APP     := $(BUILD)/TurboPower.app
DAEMON  := $(BUILD)/turbopower-daemon

.PHONY: all daemon app clean

all: daemon app

daemon:
	@echo "[swiftc] daemon"
	@mkdir -p $(BUILD)
	@$(SWIFTC) -O daemon/Daemon.swift -o $(DAEMON)

app:
	@echo "[swiftc] app"
	@mkdir -p $(APP)/Contents/MacOS
	@$(SWIFTC) -O -parse-as-library app/TurboPowerApp.swift -o $(APP)/Contents/MacOS/TurboPower
	@mkdir -p $(APP)/Contents
	@cp app/Info.plist $(APP)/Contents/Info.plist
	@cp install.sh $(BUILD)/install.sh
	@cp setup-autostart.sh $(BUILD)/setup-autostart.sh
	@rm -rf $(BUILD)/staging
	@cp -R staging $(BUILD)/staging
	@echo "Built $(APP)"

clean:
	rm -rf $(BUILD)