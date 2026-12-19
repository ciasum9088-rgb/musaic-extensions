import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

Future<ArtworkReference> verifyRenewal(
  ExtensionInstance instance,
  MusicEntity owner,
) async {
  final cover = ArtworkReference.fromWire(
    owner.ref.sourceId,
    owner.extra['artwork'],
  );
  final ref = cover.ref;
  if (ref.scope != ResourceScope.catalog ||
      ref.id != '${owner.ref.kind.name}:${owner.ref.id}' ||
      cover.version == null ||
      cover.rendition == null) {
    throw StateError('Expected a renewable catalog cover');
  }

  Future<Page<ArtworkReference>> renew({
    ResourceId? item,
    String? version,
    String? rendition,
  }) => instance.queryArtwork(
    CatalogQuery(
      item: item ?? ref,
      artworkVersion: version ?? cover.version,
      artworkRendition: rendition ?? cover.rendition,
      limit: 1,
    ),
  );

  final fresh = (await renew()).items.single;
  if (fresh.ref.id != ref.id ||
      fresh.ref.scope != ref.scope ||
      fresh.version != cover.version ||
      fresh.rendition != cover.rendition) {
    throw StateError('Renewal changed the cover identity');
  }
  final personal = ResourceId(
    ref.sourceId,
    ref.kind,
    ref.id,
    scope: ResourceScope.account,
  );
  if ((await renew(version: 'changed')).items.isNotEmpty ||
      (await renew(rendition: 'different')).items.isNotEmpty ||
      (await renew(item: personal)).items.isNotEmpty) {
    throw StateError(
      'Renewal accepted a different version, rendition or account scope',
    );
  }
  return fresh;
}
