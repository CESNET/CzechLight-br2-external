CZECHLIGHT_PERF_BOOT_DEPENDENCIES = systemd linux-tools

define CZECHLIGHT_PERF_BOOT_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 -t $(TARGET_DIR)/usr/libexec/czechlight-perf-boot \
		$(BR2_EXTERNAL_CZECHLIGHT_PATH)/package/czechlight-perf-boot/start.sh \
		$(BR2_EXTERNAL_CZECHLIGHT_PATH)/package/czechlight-perf-boot/finish.sh
	$(INSTALL) -D -m 0644 -t $(TARGET_DIR)/usr/lib/systemd/system \
		$(BR2_EXTERNAL_CZECHLIGHT_PATH)/package/czechlight-perf-boot/czechlight-perf-boot.service
endef

$(eval $(generic-package))
