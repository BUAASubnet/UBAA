# shellcheck shell=bash
# Core-live 与 verify-live 共享的受支持功能清单；各入口保留自己的错误文案。

ubaa_live_feature_supported() {
  case "${1:-}" in
    all|auth|sso_coexistence|user|schedule|exam|grades|classroom|spoc|spoc_classroom|judge|signin|ygdk|libbook|bykc|cgyy|evaluation|ihome|health_cloud|portal|network|finance|dormitory|library_loans)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}
