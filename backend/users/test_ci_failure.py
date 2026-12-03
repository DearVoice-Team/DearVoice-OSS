from django.test import SimpleTestCase


# CI 실패 확인용 테스트입니다. 머지 금지 (#67)
class CIFailureCheckTest(SimpleTestCase):
    def test_ci_should_fail(self):
        self.assertEqual(1, 2, "CI 실패 확인용 테스트입니다. 머지 금지")
