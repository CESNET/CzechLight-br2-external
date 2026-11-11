CZECHLIGHT_REVERSE_PROXY_DEPENDENCIES = systemd

define CZECHLIGHT_REVERSE_PROXY_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 -t $(TARGET_DIR)/usr/lib/systemd/system/ \
		$(CZECHLIGHT_REVERSE_PROXY_PKGDIR)/nghttpx.service
	$(INSTALL) -D -m 0644 $(CZECHLIGHT_REVERSE_PROXY_PKGDIR)/nghttpx.conf \
		$(TARGET_DIR)/etc/nghttpx/nghttpx.conf
	$(INSTALL) -D -m 0755 -t $(TARGET_DIR)/usr/libexec/czechlight-reverse-proxy/ \
		$(CZECHLIGHT_REVERSE_PROXY_PKGDIR)/nghttpx-tls-cert.sh
endef

$(eval $(generic-package))
