import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

/// EAF Connect Live Web Portal Screen
/// Loads https://eafconnect.com directly with:
/// • 100% real-time data sync with live Hostinger website
/// • Permanent one-time login via encrypted credential storage (auto re-auth on 2h session expiry)
/// • Clean mobile login UI (hides web-only demo/snapshot sections)
/// • Native pull-to-refresh & sleek top loading progress indicator
/// • Android back button web history navigation
/// • Deep link routing for WhatsApp, phone calls (tel:), and emails (mailto:)
/// • Clean native offline fallback screen
class PortalScreen extends StatefulWidget {
  final String initialUrl;
  const PortalScreen({
    super.key,
    this.initialUrl = 'https://eafconnect.com/member/dashboard',
  });

  @override
  State<PortalScreen> createState() => _PortalScreenState();
}

class _PortalScreenState extends State<PortalScreen> {
  static const String _credEmailKey = 'eaf_portal_saved_email';
  static const String _credPassKey = 'eaf_portal_saved_password';

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: false),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  WebViewController? _controller;
  double _loadingProgress = 0.0;
  bool _isLoading = true;
  bool _hasError = false;
  bool _isAutoLoggingIn = false;
  bool _autoLoginAttempted = false;
  bool _justLoggedOut = false;
  String _errorMessage = '';
  String? _savedEmail;
  String? _savedPassword;
  DateTime? _lastBackPress;

  bool get _hasSavedCredentials =>
      _savedEmail != null &&
      _savedEmail!.isNotEmpty &&
      _savedPassword != null &&
      _savedPassword!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _initializePortal();
  }

  Future<void> _initializePortal() async {
    await _loadSavedCredentials();
    if (!mounted) return;
    _initWebViewController();
    setState(() {});
  }

  Future<void> _loadSavedCredentials() async {
    try {
      _savedEmail = await _secureStorage.read(key: _credEmailKey);
      _savedPassword = await _secureStorage.read(key: _credPassKey);
    } catch (_) {
      _savedEmail = null;
      _savedPassword = null;
    }
  }

  Future<void> _saveCredentials(String email, String password) async {
    if (email.trim().isEmpty || password.isEmpty) return;
    _savedEmail = email.trim();
    _savedPassword = password;
    _justLoggedOut = false;
    try {
      await _secureStorage.write(key: _credEmailKey, value: _savedEmail!);
      await _secureStorage.write(key: _credPassKey, value: _savedPassword!);
    } catch (_) {}
  }

  Future<void> _clearCredentials() async {
    _savedEmail = null;
    _savedPassword = null;
    try {
      await _secureStorage.delete(key: _credEmailKey);
      await _secureStorage.delete(key: _credPassKey);
    } catch (_) {}
  }

  bool _isLoginUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('member_login') ||
        lower.endsWith('/login') ||
        lower.contains('/login?') ||
        lower.contains('/admin_login');
  }

  void _initWebViewController() {
    late final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    final WebViewController controller =
        WebViewController.fromPlatformCreationParams(params);

    if (controller.platform is AndroidWebViewController) {
      AndroidWebViewController.enableDebugging(false);
      (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }

    controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF101B35))
      ..addJavaScriptChannel(
        'EafAuthBridge',
        onMessageReceived: (JavaScriptMessage message) {
          _handleAuthBridgeMessage(message.message);
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (int progress) {
            if (mounted) {
              setState(() {
                _loadingProgress = progress / 100.0;
              });
            }
            if (progress >= 25) {
              _cleanLoginPage();
            }
          },
          onPageStarted: (String url) {
            if (url.toLowerCase().contains('/logout')) {
              _justLoggedOut = true;
              _autoLoginAttempted = false;
              _clearCredentials();
            }
            if (mounted) {
              setState(() {
                _isLoading = true;
                _hasError = false;
                if (_isLoginUrl(url) &&
                    _hasSavedCredentials &&
                    !_autoLoginAttempted &&
                    !_justLoggedOut) {
                  _isAutoLoggingIn = true;
                } else if (!_isLoginUrl(url) &&
                    !url.toLowerCase().contains('logincheck')) {
                  _isAutoLoggingIn = false;
                }
              });
            }
          },
          onPageFinished: (String url) async {
            await _cleanLoginPage();
            await _handleLoginAutomation(url);
            if (mounted) {
              setState(() {
                _isLoading = false;
                if (!_isLoginUrl(url)) {
                  _isAutoLoggingIn = false;
                  if (url.toLowerCase().contains('/member/') ||
                      url.toLowerCase().contains('/admin/')) {
                    _autoLoginAttempted = false;
                    _justLoggedOut = false;
                  }
                }
              });
            }
          },
          onWebResourceError: (WebResourceError error) {
            if (error.isForMainFrame == true && mounted) {
              setState(() {
                _hasError = true;
                _isLoading = false;
                _isAutoLoggingIn = false;
                _errorMessage = error.description;
              });
            }
          },
          onNavigationRequest: (NavigationRequest request) async {
            final url = request.url;
            final lower = url.toLowerCase();

            // Handle external schemes: tel, mailto, whatsapp, sms
            if (url.startsWith('tel:') ||
                url.startsWith('mailto:') ||
                url.startsWith('sms:') ||
                url.startsWith('whatsapp:') ||
                url.contains('wa.me/')) {
              try {
                final uri = Uri.parse(url);
                if (await canLaunchUrl(uri)) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              } catch (_) {}
              return NavigationDecision.prevent;
            }

            // Detect explicit user logout
            if (lower.contains('/logout')) {
              _justLoggedOut = true;
              _autoLoginAttempted = false;
              await _clearCredentials();
              if (mounted) {
                setState(() {
                  _isAutoLoggingIn = false;
                });
              }
            }

            // After logout, keep user on the in-app login page rather than public homepage
            if (_justLoggedOut &&
                (url == 'https://eafconnect.com/' ||
                    url == 'https://eafconnect.com/?auth=1' ||
                    url == 'https://eafconnect.com/index.php/?auth=1')) {
              _justLoggedOut = false;
              controller.loadRequest(Uri.parse('https://eafconnect.com/member_login'));
              return NavigationDecision.prevent;
            }

            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.initialUrl));

    _controller = controller;
  }

  Future<void> _handleAuthBridgeMessage(String raw) async {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final action = data['action'] as String?;
      if (action == 'save') {
        final email = (data['email'] ?? '').toString();
        final password = (data['password'] ?? '').toString();
        await _saveCredentials(email, password);
      } else if (action == 'login_error') {
        await _clearCredentials();
        if (mounted) {
          setState(() {
            _isAutoLoggingIn = false;
          });
        }
      }
    } catch (_) {}
  }

  /// Removes unnecessary web-only sections (1-Click Demo, Apply for Seat,
  /// and Network Snapshot / Admin showcase) on the member login page inside
  /// the mobile app so users see a clean, focused sign-in form.
  Future<void> _cleanLoginPage() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.runJavaScript(_loginCleanupScript);
    } catch (_) {}
  }

  /// Binds form submit capture for permanent login and auto-submits saved
  /// credentials when the server's 2-hour PHP session expires.
  Future<void> _handleLoginAutomation(String url) async {
    final controller = _controller;
    if (controller == null) return;

    try {
      // Check for server login error alert first
      final hasErrorRaw = await controller.runJavaScriptReturningResult('''
        (function() {
          var form = document.querySelector('form[action*="loginCheck"]');
          if (!form) return 'not_login';
          var err = document.querySelector('.alert-danger');
          if (err && err.textContent.trim().length > 0) return 'error';
          return 'ok';
        })();
      ''');

      final status = hasErrorRaw.toString().replaceAll('"', '');
      if (status == 'not_login') return;

      if (status == 'error') {
        await _clearCredentials();
        if (mounted) {
          setState(() {
            _isAutoLoggingIn = false;
          });
        }
      } else if (_hasSavedCredentials && !_autoLoginAttempted && !_justLoggedOut) {
        _autoLoginAttempted = true;
        if (mounted) {
          setState(() {
            _isAutoLoggingIn = true;
          });
        }
        final emailJson = jsonEncode(_savedEmail);
        final passJson = jsonEncode(_savedPassword);
        await controller.runJavaScript('''
          (function() {
            try {
              var form = document.querySelector('form[action*="loginCheck"]');
              if (!form) return;
              var emailEl = document.getElementById('email');
              var passEl = document.getElementById('password-input');
              var remEl = document.getElementById('auth-remember-check');
              if (emailEl && passEl) {
                emailEl.value = $emailJson;
                passEl.value = $passJson;
                if (remEl) remEl.checked = true;
                HTMLFormElement.prototype.submit.call(form);
              }
            } catch (e) {}
          })();
        ''');
        return;
      }

      // Attach listener to capture credentials on manual sign-in
      await controller.runJavaScript('''
        (function() {
          try {
            var form = document.querySelector('form[action*="loginCheck"]');
            if (!form || form.dataset.eafAuthBound === '1') return;
            form.dataset.eafAuthBound = '1';
            var remEl = document.getElementById('auth-remember-check');
            if (remEl) remEl.checked = true;
            form.addEventListener('submit', function() {
              var emailEl = document.getElementById('email');
              var passEl = document.getElementById('password-input');
              if (remEl) remEl.checked = true;
              if (emailEl && passEl && window.EafAuthBridge) {
                window.EafAuthBridge.postMessage(JSON.stringify({
                  action: 'save',
                  email: emailEl.value || '',
                  password: passEl.value || ''
                }));
              }
            });
          } catch (e) {}
        })();
      ''');
    } catch (_) {
      if (mounted) {
        setState(() {
          _isAutoLoggingIn = false;
        });
      }
    }
  }

  static const String _loginCleanupScript = r'''
    (function() {
      try {
        var form = document.querySelector('form[action*="loginCheck"]');
        if (!form) return;

        if (!document.getElementById('eaf-mobile-login-cleanup')) {
          var style = document.createElement('style');
          style.id = 'eaf-mobile-login-cleanup';
          style.textContent = [
            'a[href*="/preview"], div.border-top.border-light, div.col-lg-6.text-white { display: none !important; }',
            'form[action*="loginCheck"] button[type="submit"] { margin-bottom: 0 !important; }'
          ].join('\n');
          (document.head || document.documentElement).appendChild(style);
        }

        var demoBtn = form.querySelector('a[href*="/preview"]');
        if (demoBtn) demoBtn.remove();

        var submitBtn = form.querySelector('button[type="submit"]');
        if (submitBtn) submitBtn.style.marginBottom = '0';

        // Keep logo on login page non-navigable so users don't leave into marketing site
        document.querySelectorAll('a[href="https://eafconnect.com/"]').forEach(function(a) {
          if (a.querySelector('img')) {
            a.removeAttribute('href');
          }
        });

        document.querySelectorAll('a[href*="#benefits"]').forEach(function(el) {
          var box = el.closest('div.border-top') || el.closest('div');
          if (box) box.remove();
        });

        document.querySelectorAll('.col-lg-6').forEach(function(col) {
          if (
            col.textContent.indexOf('NETWORK SNAPSHOT') !== -1 ||
            col.querySelector('a[href*="/admin"]')
          ) {
            col.remove();
          } else {
            col.classList.remove('col-lg-6');
            col.classList.add('col-12');
          }
        });

        var cardWrapper = document.querySelector('.col-xl-10.col-lg-11');
        if (cardWrapper) {
          cardWrapper.style.maxWidth = '480px';
          cardWrapper.style.margin = '0 auto';
        }
      } catch (e) {}
    })();
  ''';

  Future<void> _handlePopScope(bool didPop, dynamic result) async {
    if (didPop) return;

    final controller = _controller;
    if (controller != null && await controller.canGoBack()) {
      await controller.goBack();
      return;
    }

    final now = DateTime.now();
    if (_lastBackPress == null || now.difference(_lastBackPress!) > const Duration(seconds: 2)) {
      _lastBackPress = now;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Press back again to exit EAF Connect'),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } else {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Color(0xFF101B35),
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Color(0xFF101B35),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: _handlePopScope,
        child: Scaffold(
          backgroundColor: const Color(0xFF101B35),
          body: SafeArea(
            top: true,
            bottom: true,
            child: Column(
              children: [
                // Top progress indicator
                if (_isLoading || _isAutoLoggingIn)
                  LinearProgressIndicator(
                    value: (!_isAutoLoggingIn && _loadingProgress > 0)
                        ? _loadingProgress
                        : null,
                    minHeight: 3,
                    backgroundColor: const Color(0xFF101B35),
                    valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFC6A667)),
                  ),

                // Main body: WebView, Auto-login overlay, or Offline Error
                Expanded(
                  child: controller == null
                      ? const Center(
                          child: CircularProgressIndicator(color: Color(0xFFC6A667)),
                        )
                      : _hasError
                          ? _buildOfflineScreen()
                          : Stack(
                              children: [
                                RefreshIndicator(
                                  color: const Color(0xFFC6A667),
                                  backgroundColor: const Color(0xFF101B35),
                                  onRefresh: () async {
                                    await controller.reload();
                                  },
                                  child: WebViewWidget(controller: controller),
                                ),
                                if (_isAutoLoggingIn)
                                  Container(
                                    color: const Color(0xFF101B35),
                                    child: const Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          CircularProgressIndicator(
                                            color: Color(0xFFC6A667),
                                            strokeWidth: 3,
                                          ),
                                          SizedBox(height: 18),
                                          Text(
                                            'Signing you in...',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 16,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOfflineScreen() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: const Color(0xFF172B50),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFC6A667).withValues(alpha: 0.4), width: 2),
              ),
              child: const Icon(Icons.wifi_off_rounded, size: 40, color: Color(0xFFC6A667)),
            ),
            const SizedBox(height: 24),
            const Text(
              'No Connection',
              style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _errorMessage.isNotEmpty
                  ? _errorMessage
                  : 'Unable to reach https://eafconnect.com.\nPlease check your mobile data or Wi-Fi connection.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 28),
            ElevatedButton.icon(
              onPressed: () {
                setState(() {
                  _hasError = false;
                  _isLoading = true;
                });
                _controller?.reload();
              },
              icon: const Icon(Icons.refresh_rounded, color: Color(0xFF101B35)),
              label: const Text(
                'Retry Connection',
                style: TextStyle(
                  color: Color(0xFF101B35),
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFC6A667),
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
