/// One header of the export requests, eg. an API key.
class OtelHeader {
  const OtelHeader(this.name, this.value);

  final String name;
  final String value;

  @override
  bool operator ==(Object other) =>
      other is OtelHeader && other.name == name && other.value == value;

  @override
  int get hashCode => Object.hash(name, value);

  @override
  String toString() => '$name: ****';
}
