CZECHLIGHT_REVERSE_PROXY_DEPENDENCIES = systemd

define CZECHLIGHT_REVERSE_PROXY_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 -t $(TARGET_DIR)/usr/lib/systemd/system/ \
		$(CZECHLIGHT_REVERSE_PROXY_PKGDIR)/nghttpx.service
endef

$(eval $(generic-package))
