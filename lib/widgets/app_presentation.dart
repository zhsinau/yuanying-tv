import '../models/app.dart';

// An intentional, exact presentation exception. System metadata stays intact.
const filmLibraryPackage = 'com.fongmi.android.tv';
String displayAppName(App app) =>
    app.packageName == filmLibraryPackage ? '片库' : app.name;
