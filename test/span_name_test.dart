import 'package:dox_core/router/route_data.dart';
import 'package:dox_otel/src/otel_request_hook.dart';
import 'package:test/test.dart';

void main() {
  test('the span name follows a changed route path', () {
    RouteData route = RouteData(
      method: 'GET',
      path: '/users/{id}',
      controllers: <dynamic>[],
    );
    expect(OtelRequestHook.nameOf(route, 'GET', true), 'GET /users/{id}');
    expect(OtelRequestHook.nameOf(route, 'GET', true), 'GET /users/{id}');
    route.path = '/api/users/{id}';
    expect(OtelRequestHook.nameOf(route, 'GET', true), 'GET /api/users/{id}');
    expect(OtelRequestHook.nameOf(route, 'HEAD', true), 'HEAD /api/users/{id}');
    expect(OtelRequestHook.nameOf(route, 'FOO', false), 'HTTP /api/users/{id}');
  });
}
