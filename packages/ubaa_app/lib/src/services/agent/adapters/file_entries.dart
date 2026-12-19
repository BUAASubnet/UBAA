part of 'domain_reader.dart';

typedef _View = BridgeFilesView;
String fileKey(BridgeFileEntry entry) =>
    '${entry.view.name}:${entry.parent}:${entry.id}';

extension FileRead on DomainReader {
  Future<BridgeFilesPage> files(BridgeFilesRequest request) async {
    force = request.refresh == true;
    final target = request.target;
    final view =
        request.view ??
        target?.view ??
        switch (request.scope) {
          BridgeFilesScope.bhpan => _View.directory,
          BridgeFilesScope.cloudPrint => _View.documents,
          BridgeFilesScope.spocFiles => _View.courses,
          null => _changed(),
        };
    final rows = await entries(view, target, force);
    return BridgeFilesPage(items: rows, partial: partial, stale: stale);
  }

  Future<List<BridgeFileEntry>> entries(
    BridgeFilesView view,
    BridgeFileEntry? target,
    bool refresh,
  ) async {
    switch (view) {
      case _View.documents:
      case _View.scans:
        final service = client.cloudPrint ?? _changed();
        final docs = await service.documents(scans: view == _View.scans);
        if (!service.isCurrent) _changed();
        return [
          for (final doc in docs)
            BridgeFileEntry(
              id: doc.id,
              parent: '',
              name: doc.name,
              folder: false,
              updatedAt: doc.date,
              kind: view == _View.scans ? 'scan' : 'document',
              view: view,
              available: !doc.expired,
            ),
        ];
      case _View.shares:
        final shares = await (client.bhpan ?? _changed()).shares();
        return [
          for (final share in shares)
            BridgeFileEntry(
              id: share.handle,
              parent: '',
              name: share.title,
              folder: false,
              kind: 'share',
              view: view,
              available: true,
            ),
        ];
      case _View.trash:
      case _View.directory:
        return _drive(view, refresh ? target?.parent : target?.id);
      case _View.assignments:
        allow(FeatureId.spoc);
        final data = await core(
          CoreSlotId.spocAssignments,
          store.spocAssignments,
        );
        final term = data.overview;
        if (term is! SpocTermOverview) _changed();
        return [
          for (final item in term.assignments)
            BridgeFileEntry(
              id: item.assignmentId,
              route: data.resolvedRoute?.name,
              parent: item.courseId,
              name: item.title,
              folder: false,
              kind: 'assignment',
              view: view,
              available: true,
            ),
        ];
      case _View.courses:
      case _View.classroom:
        return spocFiles(view, target, refresh: refresh);
    }
  }

  Future<List<BridgeFileEntry>> _drive(
    BridgeFilesView view,
    String? directory,
  ) async {
    final service = client.bhpan ?? _changed();
    final trash = view == _View.trash;
    var parent = directory ?? '';
    ConnectionMode? route;
    if (!trash && parent.isEmpty) {
      final root = await service.read(
        const BhpanRead(BhpanReadView.personalRoot),
      );
      final item = root.items.singleOrNull ?? _changed();
      if (!item.isFolder ||
          item.scope != BhpanScope.personal ||
          item.handle.isEmpty)
        _changed();
      parent = item.handle;
      route = root.route;
      await check();
    }
    final data = await service.read(
      trash
          ? const BhpanRead(BhpanReadView.recycle)
          : BhpanRead(BhpanReadView.directory, target: parent),
    );
    if (route != null && route != data.route) _changed();
    partial |=
        data.range == BhpanListRange.firstHundred && data.items.length >= 100;
    return [
      for (final item in data.items)
        if (item.scope == (trash ? BhpanScope.recycle : BhpanScope.personal))
          BridgeFileEntry(
            id: item.handle,
            route: data.route.name,
            parent: parent,
            name: item.name,
            folder: item.isFolder,
            kind: item.isFolder ? 'folder' : 'file',
            view: view,
            size: item.bytes?.toString(),
            updatedAt: item.modifiedAt?.toIso8601String(),
            available: true,
          ),
    ];
  }

  Future<List<BridgeFileEntry>> spocFiles(
    BridgeFilesView view,
    BridgeFileEntry? target, {
    bool refresh = false,
  }) async {
    allow(FeatureId.spoc);
    final courses = await core(CoreSlotId.spocCourses, store.spocCourses);
    if (target == null || refresh && target.kind == 'course')
      return [
        for (final course in courses)
          if (course.courseId.isNotEmpty)
            BridgeFileEntry(
              id: course.courseId,
              parent: course.courseId,
              name: course.name,
              folder: true,
              kind: 'course',
              course: course.name,
              view: view,
              available: true,
            ),
      ];
    final course =
        courses
            .where(
              (item) =>
                  item.courseId == target.parent && item.name == target.course,
            )
            .singleOrNull ??
        _changed();
    if (view == _View.classroom) {
      final catalog = await (client.classroom ?? _changed()).catalog(
        course.courseId,
      );
      return [
        for (final session in catalog.data.sessions)
          BridgeFileEntry(
            id: session.subId,
            route: catalog.route.name,
            parent: course.courseId,
            name: session.title,
            folder: false,
            kind: 'classroom',
            view: view,
            course: course.name,
            available: session.status == ClassroomStatus.replay,
          ),
      ];
    }
    final directory = refresh
        ? target.directory
        : target.kind == 'course'
        ? null
        : target.id;
    final files = await (client.spocFiles ?? _changed()).courseFiles(
      course.courseId,
      folderId: directory,
    );
    return [
      for (final item in files.data)
        BridgeFileEntry(
          id: item.id,
          route: files.route.name,
          parent: course.courseId,
          directory: directory,
          name: item.name,
          folder: item.isFolder,
          kind: item.isFolder ? 'folder' : 'file',
          course: course.name,
          view: view,
          size: item.sizeText,
          updatedAt: item.uploadedAtText,
          available: item.isFolder || item.downloadAllowed,
        ),
    ];
  }
}
