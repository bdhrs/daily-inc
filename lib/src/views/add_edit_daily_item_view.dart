import 'dart:io';

import 'package:daily_inc/src/core/increment_calculator.dart';
import 'package:daily_inc/src/core/value_converter.dart';
import 'package:daily_inc/src/data/data_manager.dart';
import 'package:daily_inc/src/data/history_manager.dart';
import 'package:daily_inc/src/models/daily_thing.dart';
import 'package:daily_inc/src/models/history_entry.dart';
import 'package:daily_inc/src/models/item_type.dart';
import 'package:daily_inc/src/models/interval_type.dart';
import 'package:daily_inc/src/services/notification_service.dart';
import 'package:daily_inc/src/views/widgets/interval_selection_widget.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:daily_inc/src/views/widgets/custom_bell_selector.dart';
import 'package:daily_inc/src/core/time_converter.dart';
import 'package:permission_handler/permission_handler.dart';

class AddEditDailyItemView extends StatefulWidget {
  final DataManager dataManager;
  final DailyThing? dailyThing;
  final VoidCallback onSubmitCallback;
  final String? initialParentSequenceId;

  const AddEditDailyItemView({
    super.key,
    required this.dataManager,
    this.dailyThing,
    required this.onSubmitCallback,
    this.initialParentSequenceId,
  });

  @override
  State<AddEditDailyItemView> createState() => _AddEditDailyItemViewState();
}

class _AddEditDailyItemViewState extends State<AddEditDailyItemView> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _iconController;
  late TextEditingController _nameController;
  late TextEditingController _startDateController;
  late TextEditingController _startValueController;
  late TextEditingController _durationController;
  late TextEditingController _endValueController;
  late TextEditingController _nagTimeController;
  late TextEditingController _nagMessageController;
  late TextEditingController _categoryController; // New category controller
  late TextEditingController _startBellSoundController;
  late TextEditingController _bellSoundController; // New bell sound controller
  late TextEditingController _subdivisionsController;
  late TextEditingController _subdivisionBellSoundController;
  late TextEditingController _notesController;
  TextEditingController? _incrementController;
  late TextEditingController _incrementMinutesController;
  late TextEditingController _incrementSecondsController;
  ItemType _selectedItemType = ItemType.minutes;
  TimeOfDay? _selectedNagTime;
  final _log = Logger('AddEditDailyItemView');

  // New state variables for the unified interval widget
  IntervalType _selectedIntervalType = IntervalType.byDays;
  int _intervalValue = 1;
  List<int> _selectedWeekdays = [];
  List<String> _uniqueCategories = [];

  bool _didChangeDependencies = false;
  String? _selectedBellSoundPath; // New state variable for bell sound
  String? _selectedSubdivisionBellSoundPath;
  bool _isUpdatingFromIncrement = false;
  // A save runs through several awaits; a second back press must not start it twice.
  bool _isSubmitting = false;
  // What the form and its sequence held on open, so back saves only real edits.
  String? _openedForm;
  String? _openedParentSequenceId;
  double _todayValue = 0.0;
  bool _notificationEnabled = false;
  List<String> _childIds = [];
  List<DailyThing> _allDailyThings = [];
  bool _autoPlay = false;
  bool _autoStart = false;
  String? _parentSequenceId;
  late TextEditingController _chainDelayMinutesController;
  late TextEditingController _chainDelaySecondsController;
  String? _selectedStartBellSoundPath;

  // Template parameter tracking for automatic template saving
  DailyThing? _originalTemplate;

  @override
  void initState() {
    super.initState();
    _log.info('initState called');
    final existingItem = widget.dailyThing;
    _iconController = TextEditingController(text: existingItem?.icon);
    _nameController = TextEditingController(text: existingItem?.name);
    _startDateController = TextEditingController(
      text: existingItem != null
          ? DateFormat('yyyy-MM-dd').format(existingItem.startDate)
          : DateFormat('yyyy-MM-dd').format(DateTime.now()),
    );
    _startValueController =
        TextEditingController(text: existingItem?.startValue.toString());
    _durationController =
        TextEditingController(text: existingItem?.duration.toString() ?? '30');
    _endValueController =
        TextEditingController(text: existingItem?.endValue.toString());
    _nagTimeController = TextEditingController();
    _nagMessageController = TextEditingController();
    _categoryController = TextEditingController(
        text:
            (existingItem?.category == null || existingItem?.category == 'None')
                ? ''
                : existingItem!
                    .category); // Initialize category controller properly

    _incrementController = TextEditingController();
    _incrementMinutesController = TextEditingController();
    _incrementSecondsController = TextEditingController();

    _startValueController.addListener(_updateIncrementField);
    _endValueController.addListener(_updateIncrementField);
    _durationController.addListener(_updateIncrementField);
    _incrementMinutesController.addListener(_updateDurationFromIncrement);
    _incrementSecondsController.addListener(_updateDurationFromIncrement);
    _startDateController.addListener(_updateTodayValue);
    _startValueController.addListener(_updateTodayValue);
    _endValueController.addListener(_updateTodayValue);
    _durationController.addListener(_updateTodayValue);

    // Set initial increment value after all controllers are initialized
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final startValue = double.tryParse(_startValueController.text) ?? 0.0;
      final endValue = double.tryParse(_endValueController.text) ?? 0.0;

      if (startValue == endValue) {
        // If values are the same, just update the display without changing the actual values
        _updateIncrementMinutesAndSecondsFields(
            double.tryParse(_incrementController?.text ?? '0.0') ?? 0.0);
      } else {
        final increment = _calculateIncrement();
        _incrementController!.text = increment;
        _updateIncrementMinutesAndSecondsFields(
            double.tryParse(increment) ?? 0.0);
      }
      _updateTodayValue();
    });

    if (existingItem != null) {
      _log.info('Editing existing item: ${existingItem.name}');
      _selectedItemType = existingItem.itemType;
      _selectedIntervalType = existingItem.intervalType;
      _intervalValue = existingItem.intervalValue;
      _selectedWeekdays = existingItem.intervalWeekdays;
      if (existingItem.nagTime != null) {
        _selectedNagTime = TimeOfDay.fromDateTime(existingItem.nagTime!);
      }
      _nagMessageController.text = existingItem.nagMessage ?? '';
      _notificationEnabled = existingItem.notificationEnabled;
      _selectedBellSoundPath = existingItem.bellSoundPath ??
          'assets/bells/bell1.mp3'; // Initialize bell sound path with default
      _subdivisionsController = TextEditingController(
          text: existingItem.subdivisions?.toString() ?? '1');
      _selectedSubdivisionBellSoundPath = existingItem.subdivisionBellSoundPath;
      _selectedStartBellSoundPath = existingItem.startBellSoundPath;
      _autoStart = existingItem.autoStart;
      if (existingItem.itemType == ItemType.sequence) {
        _childIds = List<String>.from(existingItem.childIds);
        _autoPlay = existingItem.autoPlay;
        final delayMins = existingItem.chainDelaySeconds ~/ 60;
        final delaySecs = existingItem.chainDelaySeconds % 60;
        _chainDelayMinutesController =
            TextEditingController(text: delayMins.toString());
        _chainDelaySecondsController =
            TextEditingController(text: delaySecs.toString().padLeft(2, '0'));
      } else {
        _chainDelayMinutesController = TextEditingController(text: '0');
        _chainDelaySecondsController = TextEditingController(text: '20');
      }
    } else {
      _log.info('Creating new item');
      _selectedBellSoundPath =
          'assets/bells/bell1.mp3'; // Set default for new items
      _subdivisionsController = TextEditingController(text: '1');
      // Initialize subdivision bell sound path for new items
      _selectedSubdivisionBellSoundPath = null;
      _selectedStartBellSoundPath = null;
      _chainDelayMinutesController = TextEditingController(text: '0');
      _chainDelaySecondsController = TextEditingController(text: '20');

      // Set default start and goal values to 30 for new MINUTES items
      if (_selectedItemType == ItemType.minutes) {
        _startValueController.text = '30.0';
        _endValueController.text = '30.0';
      }
    }
    _startBellSoundController = TextEditingController(
        text: _selectedStartBellSoundPath?.split('/').last);
    _bellSoundController = TextEditingController(
        text: _selectedBellSoundPath?.split('/').last ?? 'bell1.mp3');
    _subdivisionBellSoundController = TextEditingController(
        text: _selectedSubdivisionBellSoundPath?.split('/').last);
    _notesController = TextEditingController(text: existingItem?.notes);

    // Load unique categories for autofill (type-specific)
    _loadUniqueCategoriesForSelectedType();
    // Load all items for sequence management
    _loadAllDailyThings();

    // Store original template parameters for change detection
    _storeOriginalTemplate();

    // Registered after the increment setup above, which can adjust the duration.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openedForm = _formSnapshot();
    });
  }

  String _formSnapshot() => [
        _iconController.text,
        _nameController.text,
        _selectedItemType,
        _startDateController.text,
        _startValueController.text,
        _durationController.text,
        _endValueController.text,
        _categoryController.text,
        _selectedIntervalType,
        _intervalValue,
        _selectedWeekdays,
        _selectedNagTime,
        _nagMessageController.text,
        _notificationEnabled,
        _selectedStartBellSoundPath,
        _selectedBellSoundPath,
        _subdivisionsController.text,
        _selectedSubdivisionBellSoundPath,
        _notesController.text,
        _childIds,
        _autoPlay,
        _autoStart,
        _chainDelayMinutesController.text,
        _chainDelaySecondsController.text,
      ].join('\u0000');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _log.info('didChangeDependencies called');
    if (!_didChangeDependencies) {
      if (_selectedNagTime != null) {
        _nagTimeController.text = _selectedNagTime!.format(context);
      }
      _didChangeDependencies = true;
    }
  }

  @override
  void dispose() {
    _log.info('dispose called');
    _startValueController.removeListener(_updateIncrementField);
    _endValueController.removeListener(_updateIncrementField);
    _durationController.removeListener(_updateIncrementField);
    _startDateController.removeListener(_updateTodayValue);
    _startValueController.removeListener(_updateTodayValue);
    _endValueController.removeListener(_updateTodayValue);
    _durationController.removeListener(_updateTodayValue);
    _iconController.dispose();
    _nameController.dispose();
    _startDateController.dispose();
    _startValueController.dispose();
    _durationController.dispose();
    _endValueController.dispose();
    _nagTimeController.dispose();
    _nagMessageController.dispose();
    _categoryController.dispose(); // Dispose category controller
    _startBellSoundController.dispose();
    _bellSoundController.dispose(); // Dispose bell sound controller
    _subdivisionsController.dispose();
    _subdivisionBellSoundController.dispose();
    _chainDelayMinutesController.dispose();
    _chainDelaySecondsController.dispose();
    _notesController.dispose();
    _incrementController?.dispose();
    _incrementMinutesController.dispose();
    _incrementSecondsController.dispose();
    super.dispose();
  }

  /// Store the original template parameters for change detection
  void _storeOriginalTemplate() {
    final existingItem = widget.dailyThing;
    if (existingItem != null) {
      // Create a copy without history to track only template parameters
      _originalTemplate = existingItem.copyWith(history: []);
    } else {
      // For new items, create a template from current form values
      try {
        final startDate =
            DateFormat('yyyy-MM-dd').parse(_startDateController.text);
        final startValue = double.tryParse(_startValueController.text) ?? 0.0;
        final endValue = double.tryParse(_endValueController.text) ?? 0.0;
        final duration = int.tryParse(_durationController.text) ?? 1;

        _originalTemplate = DailyThing(
          name: _nameController.text,
          icon: _iconController.text,
          itemType: _selectedItemType,
          startDate: startDate,
          startValue: startValue,
          duration: duration,
          endValue: endValue,
          category: _categoryController.text.isEmpty
              ? 'None'
              : _categoryController.text,
          intervalType: _selectedIntervalType,
          intervalValue: _intervalValue,
          intervalWeekdays: _selectedWeekdays,
          bellSoundPath: _selectedBellSoundPath,
          subdivisions: int.tryParse(_subdivisionsController.text),
          subdivisionBellSoundPath: _selectedSubdivisionBellSoundPath,
          notes: _notesController.text,
          history: [],
        );
      } catch (e) {
        _log.warning('Could not create initial template: $e');
        _originalTemplate = null;
      }
    }
  }

  /// Check if template parameters have changed
  bool _haveTemplateParametersChanged() {
    if (_originalTemplate == null) return false;

    try {
      final currentTemplate = DailyThing(
        name: _nameController.text,
        icon: _iconController.text,
        itemType: _selectedItemType,
        startDate: DateFormat('yyyy-MM-dd').parse(_startDateController.text),
        startValue: double.tryParse(_startValueController.text) ?? 0.0,
        duration: int.tryParse(_durationController.text) ?? 1,
        endValue: double.tryParse(_endValueController.text) ?? 0.0,
        category: _categoryController.text.isEmpty
            ? 'None'
            : _categoryController.text,
        intervalType: _selectedIntervalType,
        intervalValue: _intervalValue,
        intervalWeekdays: _selectedWeekdays,
        bellSoundPath: _selectedBellSoundPath,
        subdivisions: int.tryParse(_subdivisionsController.text),
        subdivisionBellSoundPath: _selectedSubdivisionBellSoundPath,
        notes: _notesController.text,
        history: [],
      );

      // Compare template parameters (excluding history and ID)
      return _originalTemplate!.name != currentTemplate.name ||
          _originalTemplate!.icon != currentTemplate.icon ||
          _originalTemplate!.itemType != currentTemplate.itemType ||
          _originalTemplate!.startDate != currentTemplate.startDate ||
          _originalTemplate!.startValue != currentTemplate.startValue ||
          _originalTemplate!.duration != currentTemplate.duration ||
          _originalTemplate!.endValue != currentTemplate.endValue ||
          _originalTemplate!.category != currentTemplate.category ||
          _originalTemplate!.intervalType != currentTemplate.intervalType ||
          _originalTemplate!.intervalValue != currentTemplate.intervalValue ||
          !_listsEqual(_originalTemplate!.intervalWeekdays,
              currentTemplate.intervalWeekdays) ||
          _originalTemplate!.bellSoundPath != currentTemplate.bellSoundPath ||
          _originalTemplate!.subdivisions != currentTemplate.subdivisions ||
          _originalTemplate!.subdivisionBellSoundPath !=
              currentTemplate.subdivisionBellSoundPath ||
          _originalTemplate!.notes != currentTemplate.notes;
    } catch (e) {
      _log.warning('Error checking template parameter changes: $e');
      return false;
    }
  }

  /// Helper method to compare lists of integers
  bool _listsEqual(List<int>? list1, List<int>? list2) {
    if (list1 == null && list2 == null) return true;
    if (list1 == null || list2 == null) return false;
    if (list1.length != list2.length) return false;
    for (int i = 0; i < list1.length; i++) {
      if (list1[i] != list2[i]) return false;
    }
    return true;
  }

  void _updateTodayValue() {
    try {
      final startDate =
          DateFormat('yyyy-MM-dd').parse(_startDateController.text);
      final startValue = double.tryParse(_startValueController.text) ?? 0.0;
      final endValue = double.tryParse(_endValueController.text) ?? 0.0;
      final duration = int.tryParse(_durationController.text) ?? 1;

      final tempItem = DailyThing(
        name: _nameController.text,
        itemType: _selectedItemType,
        startDate: startDate,
        startValue: startValue,
        duration: duration,
        endValue: endValue,
        history: widget.dailyThing?.history ?? [],
      );

      setState(() {
        _todayValue = IncrementCalculator.calculateTodayValue(tempItem);
      });
    } catch (e) {
      setState(() {
        _todayValue = 0.0;
      });
    }
  }

  String _calculateIncrement() {
    try {
      final startValue = double.tryParse(_startValueController.text) ?? 0.0;
      final endValue = double.tryParse(_endValueController.text) ?? 0.0;
      final durationInDays = int.tryParse(_durationController.text);

      if (durationInDays == null || durationInDays <= 0) return '0.0';

      final numIncrements = _selectedIntervalType == IntervalType.byDays
          ? (durationInDays / _intervalValue).round()
          : durationInDays;

      if (numIncrements <= 0) return '0.0';

      final increment = (endValue - startValue) / numIncrements;
      return increment.toStringAsFixed(2);
    } catch (e) {
      return '0.0';
    }
  }

  void _updateIncrementField() {
    if (_isUpdatingFromIncrement) return;

    // Check if start and end values are the same
    final startValue = double.tryParse(_startValueController.text) ?? 0.0;
    final endValue = double.tryParse(_endValueController.text) ?? 0.0;

    if (startValue == endValue) {
      // If values are the same, just update the display without changing the actual values
      _updateIncrementMinutesAndSecondsFields(
          double.tryParse(_incrementController?.text ?? '0.0') ?? 0.0);
      setState(() {});
      return;
    }

    if (_incrementController != null) {
      final increment = _calculateIncrement();
      _incrementController!.text = increment;
      _updateIncrementMinutesAndSecondsFields(
          double.tryParse(increment) ?? 0.0);
      setState(() {});
    }
  }

  void _updateIncrementMinutesAndSecondsFields(double increment) {
    final components = TimeConverter.fromDecimalMinutes(increment);
    _incrementMinutesController.text = components.minutes.toString();
    _incrementSecondsController.text = components.seconds.toString();
  }

  void _updateDurationFromIncrement() {
    // Check if start and end values are the same
    final startValue = double.tryParse(_startValueController.text) ?? 0.0;
    final endValue = double.tryParse(_endValueController.text) ?? 0.0;

    if (startValue == endValue) {
      // If values are the same, don't update duration
      return;
    }

    _isUpdatingFromIncrement = true;
    try {
      final minutes = int.tryParse(_incrementMinutesController.text) ?? 0;
      final seconds = int.tryParse(_incrementSecondsController.text) ?? 0;
      final increment = TimeConverter.toDecimalMinutes(minutes, seconds);

      if (increment == 0) {
        _isUpdatingFromIncrement = false;
        return;
      }

      _incrementController!.text = increment.toStringAsFixed(2);

      final startValue = double.tryParse(_startValueController.text) ?? 0.0;
      final endValue = double.tryParse(_endValueController.text) ?? 0.0;

      if (increment == 0) return;

      final numIncrements = ((endValue - startValue) / increment).round();
      if (numIncrements > 0) {
        final durationInDays = _selectedIntervalType == IntervalType.byDays
            ? numIncrements * _intervalValue
            : numIncrements;
        _durationController.text = durationInDays.toString();
        setState(() {});
      }
    } catch (e) {
      _log.warning('Error calculating duration from increment: $e');
    }
    _isUpdatingFromIncrement = false;
  }

  void _updateDurationFromIncrementReps() {
    // Check if start and end values are the same
    final startValue = double.tryParse(_startValueController.text) ?? 0.0;
    final endValue = double.tryParse(_endValueController.text) ?? 0.0;

    if (startValue == endValue) {
      // If values are the same, don't update duration
      return;
    }

    _isUpdatingFromIncrement = true;
    try {
      final increment = double.tryParse(_incrementController!.text) ?? 0.0;

      if (increment == 0) {
        _isUpdatingFromIncrement = false;
        return;
      }

      final startValue = double.tryParse(_startValueController.text) ?? 0.0;
      final endValue = double.tryParse(_endValueController.text) ?? 0.0;

      if (increment == 0) return;

      final newDuration = ((endValue - startValue) / increment).round();
      if (newDuration > 0) {
        _durationController.text = newDuration.toString();
        setState(() {});
      }
    } catch (e) {
      _log.warning('Error calculating duration from increment: $e');
    }
    _isUpdatingFromIncrement = false;
  }

  Future<void> _loadAllDailyThings() async {
    try {
      final items = await widget.dataManager.loadData();
      if (!mounted) return;
      String? parentSeqId;
      if (widget.dailyThing != null &&
          widget.dailyThing!.itemType != ItemType.sequence) {
        for (final item in items) {
          if (item.itemType == ItemType.sequence &&
              item.childIds.contains(widget.dailyThing!.id)) {
            parentSeqId = item.id;
            break;
          }
        }
      }
      setState(() {
        _allDailyThings = items;
        _parentSequenceId = parentSeqId ?? widget.initialParentSequenceId;
        _openedParentSequenceId = _parentSequenceId;
      });
    } catch (e) {
      _log.warning('Could not load all items: $e');
    }
  }

  Future<void> _showAddChildrenDialog() async {
    final available = _allDailyThings
        .where((item) =>
            item.itemType != ItemType.sequence &&
            !_childIds.contains(item.id) &&
            !item.isArchived)
        .toList();

    if (available.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No items available to add')),
        );
      }
      return;
    }

    final selected = <String>{};
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add Items'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: available
                  .map((item) => CheckboxListTile(
                        title: Text(
                            '${item.icon != null ? '${item.icon} ' : ''}${item.name}'),
                        value: selected.contains(item.id),
                        onChanged: (v) => setDialogState(() {
                          if (v == true) {
                            selected.add(item.id);
                          } else {
                            selected.remove(item.id);
                          }
                        }),
                      ))
                  .toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                setState(() => _childIds.addAll(selected));
                Navigator.of(ctx).pop();
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSequenceChildrenWidgets() {
    if (_childIds.isEmpty) {
      return [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('No items yet.',
              style: TextStyle(color: Colors.grey)),
        ),
      ];
    }
    return _childIds.map((id) {
      final item = _allDailyThings.cast<DailyThing?>().firstWhere(
            (i) => i?.id == id,
            orElse: () => null,
          );
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
            '${item?.icon != null ? '${item!.icon} ' : ''}${item?.name ?? id}'),
        trailing: IconButton(
          icon: const Icon(Icons.remove_circle_outline),
          onPressed: () => setState(() => _childIds.remove(id)),
        ),
      );
    }).toList();
  }

  /// Load unique categories for autofill for the currently selected type
  Future<void> _loadUniqueCategoriesForSelectedType() async {
    _log.info('Loading unique categories for type $_selectedItemType');
    try {
      final categories = await widget.dataManager
          .getUniqueCategoriesForType(_selectedItemType);
      setState(() {
        _uniqueCategories = categories;
      });
    } catch (e, s) {
      _log.severe('Error loading type-specific unique categories', e, s);
    }
  }

  static bool _isTimeBased(ItemType type) =>
      type == ItemType.minutes || type == ItemType.stopwatch;

  static bool _supportsAutoStart(ItemType type) =>
      type == ItemType.sequence || _isTimeBased(type);

  int _parseChainDelay() {
    final mins = int.tryParse(_chainDelayMinutesController.text) ?? 0;
    final secs = int.tryParse(_chainDelaySecondsController.text) ?? 20;
    return (mins * 60 + secs).clamp(0, 3600);
  }

  Widget _buildBellPicker({
    required String label,
    required TextEditingController controller,
    required String? selectedPath,
    required void Function(String path) onSelected,
  }) {
    Future<void> openPicker() async {
      final picked = await showDialog<String?>(
        context: context,
        builder: (ctx) =>
            CustomBellSelectorDialog(initialBellSoundPath: selectedPath),
      );
      if (picked != null) onSelected(picked);
    }

    return TextFormField(
      controller: controller,
      readOnly: true,
      decoration: InputDecoration(
        labelText: label,
        hintText: 'None',
        prefixIcon: const Icon(Icons.notifications_active),
        suffixIcon: IconButton(
          icon: const Icon(Icons.arrow_forward_ios),
          onPressed: openPicker,
        ),
      ),
      onTap: openPicker,
    );
  }

  void _submitDailyItem() async {
    _log.info('Attempting to submit daily item');
    if (_isSubmitting) return;
    if (_formKey.currentState!.validate()) {
      _isSubmitting = true;
      _log.info('Form is valid');
      try {
        // Trim all text inputs
        _iconController.text = _iconController.text.trim();
        _nameController.text = _nameController.text.trim();
        _categoryController.text = _categoryController.text.trim();
        _nagMessageController.text = _nagMessageController.text.trim();

        final startDate = DateFormat(
          'yyyy-MM-dd',
        ).parse(_startDateController.text.trim());

        // For CHECK and PERCENTAGE items, use default values since the fields are hidden
        final double startValue;
        final int duration;
        final double endValue;

        if (_selectedItemType == ItemType.check ||
            _selectedItemType == ItemType.percentage ||
            _selectedItemType == ItemType.trend ||
            _selectedItemType == ItemType.stopwatch ||
            _selectedItemType == ItemType.sequence) {
          startValue = 0.0;
          duration = 1;
          endValue = 0.0;
        } else {
          startValue = double.parse(_startValueController.text.trim());
          duration = int.parse(_durationController.text.trim());
          endValue = double.parse(_endValueController.text.trim());
        }

        final DateTime? nagTime;
        if (_selectedNagTime != null) {
          final now = DateTime.now();
          // Create the nag time for today at the selected time
          DateTime scheduledTime = DateTime(now.year, now.month, now.day,
              _selectedNagTime!.hour, _selectedNagTime!.minute);

          // Ensure the time is in the future
          if (scheduledTime.isBefore(now)) {
            scheduledTime = scheduledTime.add(const Duration(days: 1));
          }

          nagTime = scheduledTime;
        } else {
          nagTime = null;
        }

        // Update existing history entries to reflect new progression parameters if needed
        List<HistoryEntry> updatedHistory = widget.dailyThing?.history ?? [];
        if (widget.dailyThing != null) {
          // Only update if progression parameters actually changed
          final oldStartValue = widget.dailyThing!.startValue;
          final oldEndValue = widget.dailyThing!.endValue;
          final oldDuration = widget.dailyThing!.duration;
          final oldStartDate = widget.dailyThing!.startDate;

          if (oldStartValue != startValue ||
              oldEndValue != endValue ||
              oldDuration != duration ||
              oldStartDate != startDate) {
            // Progression parameters changed, update history entries
            updatedHistory =
                HistoryManager.updateHistoryEntriesWithNewParameters(
              history: widget.dailyThing!.history,
              newStartValue: startValue,
              newEndValue: endValue,
              newDuration: duration,
              newStartDate: startDate,
            );
          }
        }

        // Handle interval logic
        var finalIntervalType = _selectedIntervalType;
        var finalIntervalValue = _intervalValue;
        var finalIntervalWeekdays = _selectedWeekdays;

        if (_selectedIntervalType == IntervalType.byWeekdays) {
          if (finalIntervalWeekdays.isEmpty) {
            // No weekdays selected, revert to default
            finalIntervalType = IntervalType.byDays;
            finalIntervalValue = 1;
          }
        }

        final newItem = DailyThing(
          id: widget.dailyThing?.id,
          icon: _iconController.text,
          name: _nameController.text,
          itemType: _selectedItemType,
          startDate: startDate,
          startValue: startValue,
          duration: duration,
          endValue: endValue,
          history: updatedHistory,
          nagTime: nagTime,
          nagMessage: _nagMessageController.text.isEmpty
              ? null
              : _nagMessageController.text,
          category: _categoryController.text.isEmpty
              ? 'None'
              : _categoryController.text,
          isPaused:
              widget.dailyThing?.isPaused ?? false, // Preserve pause state
          intervalType: finalIntervalType,
          intervalValue: finalIntervalValue,
          intervalWeekdays: finalIntervalWeekdays,
          bellSoundPath:
              _selectedBellSoundPath, // Pass the selected bell sound path
          subdivisions: int.tryParse(_subdivisionsController.text) ??
              widget.dailyThing?.subdivisions, // Preserve subdivisions
          subdivisionBellSoundPath: _selectedSubdivisionBellSoundPath ??
              widget.dailyThing
                  ?.subdivisionBellSoundPath, // Preserve subdivision bell
          notes: _notesController.text.isNotEmpty
              ? _notesController.text
              : widget.dailyThing?.notes, // Preserve notes
          notificationEnabled: _notificationEnabled,
          childIds: _selectedItemType == ItemType.sequence
              ? _childIds
              : (widget.dailyThing?.childIds ?? const []),
          autoPlay: _selectedItemType == ItemType.sequence ? _autoPlay : false,
          autoStart: _supportsAutoStart(_selectedItemType) ? _autoStart : false,
          chainDelaySeconds: _selectedItemType == ItemType.sequence
              ? _parseChainDelay()
              : (widget.dailyThing?.chainDelaySeconds ?? 20),
          startBellSoundPath: _selectedStartBellSoundPath,
        );
        _log.info('Created new DailyThing: ${newItem.name}');

        if (widget.dailyThing == null) {
          _log.info('Adding new item');
          await widget.dataManager.addDailyThing(newItem);
        } else {
          _log.info('Updating existing item');
          await widget.dataManager.updateDailyThing(newItem);
        }

        // Sweep newly claimed children from any other sequence
        if (_selectedItemType == ItemType.sequence && _childIds.isNotEmpty) {
          for (final other in _allDailyThings) {
            if (other.itemType == ItemType.sequence &&
                other.id != newItem.id) {
              final stolen =
                  other.childIds.where(_childIds.contains).toList();
              if (stolen.isNotEmpty) {
                await widget.dataManager.updateDailyThing(other.copyWith(
                  childIds: other.childIds
                      .where((id) => !_childIds.contains(id))
                      .toList(),
                ));
              }
            }
          }
        }

        // A sequence's Auto-start switch is authoritative for its children, so
        // every save re-asserts it rather than only reacting to a change. That
        // keeps a child that was edited on its own from silently disagreeing.
        if (_selectedItemType == ItemType.sequence) {
          final freshItems = await widget.dataManager.loadData();
          for (final child in freshItems) {
            if (_childIds.contains(child.id) &&
                _isTimeBased(child.itemType) &&
                child.autoStart != _autoStart) {
              await widget.dataManager
                  .updateDailyThing(child.copyWith(autoStart: _autoStart));
            }
          }
        }

        // Update sequence membership for non-sequence items.
        // Re-load from storage to avoid races with the in-memory cache,
        // which may be empty if submit happens before _loadAllDailyThings
        // completes.
        if (_selectedItemType != ItemType.sequence) {
          final freshItems = await widget.dataManager.loadData();
          final prevSeq = freshItems.cast<DailyThing?>().firstWhere(
                (s) =>
                    s?.itemType == ItemType.sequence &&
                    s!.childIds.contains(newItem.id),
                orElse: () => null,
              );
          if (prevSeq != null && prevSeq.id != _parentSequenceId) {
            await widget.dataManager.updateDailyThing(prevSeq.copyWith(
              childIds:
                  prevSeq.childIds.where((id) => id != newItem.id).toList(),
            ));
          }
          if (_parentSequenceId != null) {
            final newSeq = freshItems.cast<DailyThing?>().firstWhere(
                  (s) => s?.id == _parentSequenceId,
                  orElse: () => null,
                );
            if (newSeq != null && !newSeq.childIds.contains(newItem.id)) {
              await widget.dataManager.updateDailyThing(newSeq.copyWith(
                childIds: [...newSeq.childIds, newItem.id],
              ));
            }
          }
        }

        // Schedule or cancel notification
        if (_notificationEnabled) {
          await NotificationService().scheduleNotification(newItem);
        } else {
          await NotificationService().cancelNotification(newItem.id);
        }

        if (!mounted) return;
        _log.info('Item submitted successfully, calling callback and popping');

        // Save template automatically if template parameters changed
        if (_haveTemplateParametersChanged()) {
          _log.info(
              'Template parameters changed, saving template to backup location');
          try {
            await widget.dataManager.saveTemplateToBackupLocation();
            _log.info('Template saved successfully');
          } catch (e, s) {
            _log.warning('Failed to save template to backup location', e, s);
            // Don't show error to user - template saving is a background operation
          }
        } else {
          _log.info(
              'No template parameter changes detected, skipping template save');
        }

        widget.onSubmitCallback();
        Navigator.of(context).pop(newItem);
      } catch (e, s) {
        _isSubmitting = false;
        _log.severe('Error submitting daily item', e, s);
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    } else {
      _log.warning('Form is invalid');
    }
  }

  String _buildDescriptionText() {
    final startValue = double.tryParse(_startValueController.text) ?? 0.0;
    final endValue = double.tryParse(_endValueController.text) ?? 0.0;
    final incrementValue =
        double.tryParse(_incrementController?.text ?? '0.0') ?? 0.0;
    final duration = int.tryParse(_durationController.text) ?? 0;

    if (_selectedItemType != ItemType.minutes &&
        _selectedItemType != ItemType.reps &&
        _selectedItemType != ItemType.percentage) {
      return '';
    }

    // If start and end values are the same, show a simpler message
    if (startValue == endValue) {
      if (_selectedItemType == ItemType.minutes) {
        final valueText = TimeConverter.toMmSsString(startValue);
        String intervalText = '';
        if (_selectedIntervalType == IntervalType.byDays) {
          intervalText =
              _intervalValue == 1 ? 'per day' : 'every $_intervalValue days';
        } else {
          if (_selectedWeekdays.isNotEmpty) {
            intervalText = 'on ${_selectedWeekdays.length} selected weekdays';
          } else {
            intervalText = 'weekly';
          }
        }
        return '$valueText $intervalText';
      } else if (_selectedItemType == ItemType.reps) {
        // reps
        final valueText = startValue.toStringAsFixed(0);
        String intervalText = '';
        if (_selectedIntervalType == IntervalType.byDays) {
          intervalText =
              _intervalValue == 1 ? 'per day' : 'every $_intervalValue days';
        } else {
          if (_selectedWeekdays.isNotEmpty) {
            intervalText = 'on ${_selectedWeekdays.length} selected weekdays';
          } else {
            intervalText = 'weekly';
          }
        }
        final unitText = startValue == 1.0 ? ' rep' : ' reps';
        return '$valueText$unitText $intervalText';
      } else if (_selectedItemType == ItemType.percentage) {
        // percentage
        final valueText = startValue.toStringAsFixed(0);
        String intervalText = '';
        if (_selectedIntervalType == IntervalType.byDays) {
          intervalText =
              _intervalValue == 1 ? 'per day' : 'every $_intervalValue days';
        } else {
          if (_selectedWeekdays.isNotEmpty) {
            intervalText = 'on ${_selectedWeekdays.length} selected weekdays';
          } else {
            intervalText = 'weekly';
          }
        }
        return '$valueText% $intervalText';
      } else {
        // This should not happen, but return empty string as fallback
        return '';
      }
    }

    final increasingOrDecreasing =
        endValue > startValue ? 'Increasing' : 'Decreasing';

    String incrementText;
    String unitText;

    if (_selectedItemType == ItemType.minutes) {
      incrementText = TimeConverter.toMmSsString(incrementValue.abs());
      unitText = '';
    } else {
      // reps
      final incrementValueAbs = incrementValue.abs();
      incrementText = incrementValueAbs.toStringAsFixed(2);
      unitText = incrementValueAbs == 1.0 ? ' rep' : ' reps';
    }

    String intervalText = '';
    if (_selectedIntervalType == IntervalType.byDays) {
      intervalText =
          _intervalValue == 1 ? 'per day' : 'every $_intervalValue days';
    } else {
      if (_selectedWeekdays.isNotEmpty) {
        intervalText = 'on ${_selectedWeekdays.length} selected weekdays';
      } else {
        intervalText = 'weekly';
      }
    }

    return '$increasingOrDecreasing $incrementText$unitText $intervalText over the course of $duration days';
  }

  @override
  Widget build(BuildContext context) {
    _log.info('build called');
    final theme = Theme.of(context);
    final hintDate = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final descriptionTextStyle = Theme.of(context).textTheme.bodyMedium;

    final String startLabel;
    final String goalLabel;
    if (_selectedItemType == ItemType.minutes) {
      startLabel = 'Start (min)';
      goalLabel = 'Goal (min)';
    } else if (_selectedItemType == ItemType.reps) {
      startLabel = 'Start (reps)';
      goalLabel = 'Goal (reps)';
    } else if (_selectedItemType == ItemType.percentage) {
      startLabel = 'Start (%)';
      goalLabel = 'Goal (%)';
    } else {
      startLabel = 'Start Value';
      goalLabel = 'End Value';
    }

    final Widget screen = Scaffold(
      appBar: AppBar(
        title: Text(
          widget.dailyThing == null ? 'New Daily Thing' : 'Edit Daily Thing',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Basic Information',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _iconController,
                        decoration: const InputDecoration(
                          labelText: 'Icon',
                          hintText: 'e.g. 🚀',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _nameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    hintText: 'e.g. Daily Reading',
                  ),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'Please enter a name';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<ItemType>(
                  initialValue: _selectedItemType,
                  items: const [
                    ItemType.sequence,
                    ItemType.minutes,
                    ItemType.stopwatch,
                    ItemType.reps,
                    ItemType.check,
                    ItemType.percentage,
                    ItemType.trend,
                  ].map((type) {
                    IconData icon;
                    String name;

                    switch (type) {
                      case ItemType.sequence:
                        icon = Icons.playlist_play;
                        name = 'Sequence';
                        break;
                      case ItemType.minutes:
                        icon = Icons.timer;
                        name = 'Countdown Timer';
                        break;
                      case ItemType.reps:
                        icon = Icons.repeat;
                        name = 'Repetitions';
                        break;
                      case ItemType.check:
                        icon = Icons.check_circle;
                        name = 'Checkmark';
                        break;
                      case ItemType.percentage:
                        icon = Icons.percent;
                        name = 'Percentage';
                        break;
                      case ItemType.trend:
                        icon = Icons.trending_up;
                        name = 'Trend';
                        break;
                      case ItemType.stopwatch:
                        icon = Icons.timer_outlined;
                        name = 'Stopwatch';
                        break;
                    }

                    return DropdownMenuItem(
                      value: type,
                      child: Row(
                        children: [
                          Icon(icon, size: 20),
                          const SizedBox(width: 8),
                          Text(name),
                        ],
                      ),
                    );
                  }).toList(),
                  onChanged: (value) async {
                    if (value == null) return;

                    final currentDailyThing = DailyThing(
                      name: _nameController.text,
                      itemType: _selectedItemType,
                      startDate: DateTime.now(),
                      startValue:
                          double.tryParse(_startValueController.text) ?? 0.0,
                      duration: int.tryParse(_durationController.text) ?? 30,
                      endValue:
                          double.tryParse(_endValueController.text) ?? 0.0,
                    );

                    final converted =
                        ValueConverter.convert(currentDailyThing, value);
                    final newCategories = await widget.dataManager
                        .getUniqueCategoriesForType(value);

                    final currentCategory = _categoryController.text.trim();
                    String newCategoryText = _categoryController.text;
                    if (currentCategory.isNotEmpty &&
                        !newCategories.contains(currentCategory)) {
                      newCategoryText = '';
                    }

                    setState(() {
                      _selectedItemType = value;
                      // Set default start and goal values to 30 for new MINUTES items
                      if (value == ItemType.minutes &&
                          widget.dailyThing == null) {
                        _startValueController.text = '30.0';
                        _endValueController.text = '30.0';
                      } else {
                        _startValueController.text =
                            converted.startValue.toString();
                        _endValueController.text =
                            converted.endValue.toString();
                      }
                      _uniqueCategories = newCategories;
                      _categoryController.text = newCategoryText;
                    });
                  },
                  decoration: const InputDecoration(
                    labelText: 'Type',
                  ),
                ),
                const SizedBox(height: 16),
                Autocomplete<String>(
                  key: ValueKey(_selectedItemType), // rebuild when type changes
                  initialValue:
                      TextEditingValue(text: _categoryController.text),
                  optionsBuilder: (TextEditingValue textEditingValue) {
                    final source = _uniqueCategories;
                    if (textEditingValue.text.isEmpty) {
                      return source;
                    }
                    return source.where((String option) {
                      return option
                          .toLowerCase()
                          .contains(textEditingValue.text.toLowerCase());
                    });
                  },
                  onSelected: (String selection) {
                    _categoryController.text = selection;
                  },
                  fieldViewBuilder: (BuildContext context,
                      TextEditingController fieldTextEditingController,
                      FocusNode fieldFocusNode,
                      VoidCallback onFieldSubmitted) {
                    // Post-build callback to safely update the controller
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted &&
                          fieldTextEditingController.text !=
                              _categoryController.text) {
                        fieldTextEditingController.text =
                            _categoryController.text;
                      }
                    });

                    return TextFormField(
                      controller: fieldTextEditingController,
                      focusNode: fieldFocusNode,
                      onChanged: (value) {
                        _categoryController.text = value;
                      },
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Category',
                        hintText: 'e.g. Health, Work, etc.',
                      ),
                    );
                  },
                ),
                const SizedBox(height: 24),
                IntervalSelectionWidget(
                  initialIntervalType: _selectedIntervalType,
                  initialIntervalValue: _intervalValue,
                  initialWeekdays: _selectedWeekdays,
                  onChanged: (type, value, weekdays) {
                    setState(() {
                      _selectedIntervalType = type;
                      _intervalValue = value ?? 1;
                      _selectedWeekdays = weekdays ?? [];
                    });
                    _updateIncrementField();
                  },
                ),
                if (_isTimeBased(_selectedItemType)) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-start'),
                    subtitle: const Text(
                        'Start the timer automatically when this item is opened'),
                    value: _autoStart,
                    onChanged: (v) => setState(() => _autoStart = v),
                  ),
                ],
                if (_selectedItemType == ItemType.sequence) ...[
                  const SizedBox(height: 24),
                  Text(
                    'Sequence Options',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-advance'),
                    subtitle: const Text(
                        'Automatically play next item when the timer ends'),
                    value: _autoPlay,
                    onChanged: (v) => setState(() => _autoPlay = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-start'),
                    subtitle: const Text(
                        'Start every item in this sequence automatically without a tap'),
                    value: _autoStart,
                    onChanged: (v) => setState(() => _autoStart = v),
                  ),
                  const SizedBox(height: 16),
                  Text('Delay between items',
                      style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      SizedBox(
                        width: 90,
                        child: TextFormField(
                          controller: _chainDelayMinutesController,
                          decoration: const InputDecoration(labelText: 'min'),
                          keyboardType: TextInputType.number,
                          validator: (v) {
                            if (v != null && v.isNotEmpty &&
                                int.tryParse(v) == null) {
                              return 'Number';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 90,
                        child: TextFormField(
                          controller: _chainDelaySecondsController,
                          decoration: const InputDecoration(labelText: 'sec'),
                          keyboardType: TextInputType.number,
                          validator: (v) {
                            if (v != null && v.isNotEmpty) {
                              final n = int.tryParse(v);
                              if (n == null || n < 0 || n > 59) {
                                return '0–59';
                              }
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text('Items', style: theme.textTheme.titleSmall),
                  ..._buildSequenceChildrenWidgets(),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _showAddChildrenDialog,
                    icon: const Icon(Icons.add),
                    label: const Text('Add Items'),
                  ),
                ],
                if (_selectedItemType != ItemType.sequence &&
                    _allDailyThings.any(
                        (i) => i.itemType == ItemType.sequence)) ...[
                  const SizedBox(height: 24),
                  Text(
                    'Sequence',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String?>(
                    key: ValueKey(_parentSequenceId),
                    initialValue: _parentSequenceId,
                    decoration: const InputDecoration(
                      labelText: 'Belongs to sequence',
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('None'),
                      ),
                      ..._allDailyThings
                          .where((i) => i.itemType == ItemType.sequence)
                          .map((seq) => DropdownMenuItem<String?>(
                                value: seq.id,
                                child: Text(
                                    '${seq.icon != null ? '${seq.icon} ' : ''}${seq.name}'),
                              )),
                    ],
                    onChanged: (value) =>
                        setState(() => _parentSequenceId = value),
                  ),
                ],
                if (_selectedItemType != ItemType.sequence) ...[
                const SizedBox(height: 24),
                Text(
                  'Incremental Progress',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _startDateController,
                        decoration: InputDecoration(
                          labelText: 'Start Date (YYYY-MM-DD)',
                          hintText: hintDate,
                          prefixIcon: const Icon(Icons.calendar_today),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'Please enter a start date';
                          }
                          try {
                            DateFormat('yyyy-MM-dd').parse(value);
                            return null;
                          } catch (e) {
                            return 'Invalid date format';
                          }
                        },
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.today),
                      tooltip: "Use today's date",
                      onPressed: () {
                        final today =
                            DateFormat('yyyy-MM-dd').format(DateTime.now());
                        _startDateController.text = today;
                      },
                    ),
                  ],
                ),
                // Hide start/end values and duration for CHECK and PERCENTAGE items
                if (_selectedItemType != ItemType.check &&
                    _selectedItemType != ItemType.percentage &&
                    _selectedItemType != ItemType.trend &&
                    _selectedItemType != ItemType.stopwatch) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _startValueController,
                          decoration: InputDecoration(
                            labelText: startLabel,
                            hintText: '0.0',
                          ),
                          keyboardType: TextInputType.number,
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return 'Please enter a start value';
                            }
                            if (double.tryParse(value) == null) {
                              return 'Please enter a valid number';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: TextFormField(
                          controller: _endValueController,
                          decoration: InputDecoration(
                            labelText: goalLabel,
                            hintText: '0.0',
                          ),
                          keyboardType: TextInputType.number,
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return 'Please enter an end value';
                            }
                            if (double.tryParse(value) == null) {
                              return 'Please enter a valid number';
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  if (() {
                    final startValue =
                        double.tryParse(_startValueController.text) ?? 0.0;
                    final endValue =
                        double.tryParse(_endValueController.text) ?? 0.0;
                    return startValue != endValue;
                  }()) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _durationController,
                            decoration: InputDecoration(
                              labelText: 'Duration (days)',
                              hintText: '30',
                              prefixIcon: const Icon(Icons.schedule),
                            ),
                            keyboardType: TextInputType.number,
                            onChanged: (value) {
                              if (value.isNotEmpty) {
                                if (_selectedItemType == ItemType.minutes) {
                                  _updateIncrementField();
                                } else {
                                  _updateIncrementField();
                                }
                              }
                            },
                            validator: (value) {
                              final startValue =
                                  double.tryParse(_startValueController.text) ??
                                      0.0;
                              final endValue =
                                  double.tryParse(_endValueController.text) ??
                                      0.0;

                              // Skip validation if start and end values are the same
                              if (startValue == endValue) return null;

                              if (value == null || value.isEmpty) {
                                return 'Please enter a duration';
                              }
                              final duration = int.tryParse(value);
                              if (duration == null) {
                                return 'Please enter a valid number';
                              }
                              if (duration <= 0) {
                                return 'Duration must be positive';
                              }
                              return null;
                            },
                          ),
                        ),
                        const SizedBox(width: 16),
                        if (_selectedItemType == ItemType.minutes) ...[
                          Expanded(
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    controller: _incrementMinutesController,
                                    decoration: InputDecoration(
                                      labelText: 'Incr. Min',
                                      hintText: '0',
                                    ),
                                    keyboardType: TextInputType.number,
                                    onChanged: (value) {
                                      if (_selectedItemType ==
                                          ItemType.minutes) {
                                        _updateDurationFromIncrement();
                                      } else {
                                        _updateDurationFromIncrementReps();
                                      }
                                    },
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextFormField(
                                    controller: _incrementSecondsController,
                                    decoration: InputDecoration(
                                      labelText: 'Sec',
                                      hintText: '0',
                                    ),
                                    keyboardType: TextInputType.number,
                                    onChanged: (value) {
                                      if (_selectedItemType ==
                                          ItemType.minutes) {
                                        _updateDurationFromIncrement();
                                      } else {
                                        _updateDurationFromIncrementReps();
                                      }
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else ...[
                          Expanded(
                            child: TextFormField(
                              controller: _incrementController,
                              decoration: InputDecoration(
                                labelText: 'Increment',
                                hintText: '0.0',
                              ),
                              keyboardType: TextInputType.number,
                              onChanged: (value) {
                                if (_selectedItemType == ItemType.minutes) {
                                  _updateDurationFromIncrement();
                                } else {
                                  _updateDurationFromIncrementReps();
                                }
                              },
                              validator: (value) {
                                final startValue = double.tryParse(
                                        _startValueController.text) ??
                                    0.0;
                                final endValue =
                                    double.tryParse(_endValueController.text) ??
                                        0.0;

                                // Skip validation if start and end values are the same
                                if (startValue == endValue) return null;

                                if (value == null || value.isEmpty) {
                                  return 'Please enter an increment';
                                }
                                if (double.tryParse(value) == null) {
                                  return 'Please enter a valid number';
                                }
                                return null;
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    _buildDescriptionText(),
                    style: descriptionTextStyle,
                    textAlign: TextAlign.left,
                  ),
                ],
                ],
                const SizedBox(height: 24),
                Text(
                  'Notification',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Enable Daily Notification'),
                  value: _notificationEnabled,
                  onChanged: (value) async {
                    if (value) {
                      final hasNotificationPerm =
                          await Permission.notification.status;
                      if (!hasNotificationPerm.isGranted && mounted) {
                        final shouldOpenSettings = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('Notification Permission'),
                            content: const Text(
                              'To receive notifications, please grant notification permission in Settings.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context, false),
                                child: const Text('Cancel'),
                              ),
                              ElevatedButton(
                                onPressed: () => Navigator.pop(context, true),
                                child: const Text('Open Settings'),
                              ),
                            ],
                          ),
                        );
                        if (shouldOpenSettings == true) {
                          await NotificationService().openExactAlarmSettings();
                        }
                        return;
                      }

                      final hasExactAlarmPerm = await NotificationService()
                          .checkExactAlarmPermission();
                      if (!hasExactAlarmPerm && mounted) {
                        final shouldRequest = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('Exact Alarm Permission'),
                            content: const Text(
                              'For precise notification timing, please enable "Alarms & reminders" in Settings.\n\n'
                              'This ensures your notifications fire at exactly the scheduled time.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context, false),
                                child: const Text('Cancel'),
                              ),
                              ElevatedButton(
                                onPressed: () => Navigator.pop(context, true),
                                child: const Text('Open Settings'),
                              ),
                            ],
                          ),
                        );
                        if (shouldRequest == true) {
                          await NotificationService()
                              .requestExactAlarmPermission();
                        }
                        return;
                      }
                    }
                    setState(() {
                      _notificationEnabled = value;
                    });
                  },
                ),
                if (_notificationEnabled) ...[
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _nagTimeController,
                    decoration: const InputDecoration(
                      labelText: 'Time',
                      hintText: 'HH:mm',
                      prefixIcon: Icon(Icons.alarm),
                    ),
                    readOnly: true,
                    onTap: () async {
                      final TimeOfDay? picked = await showTimePicker(
                        context: context,
                        initialTime: _selectedNagTime ??
                            const TimeOfDay(hour: 9, minute: 0),
                      );
                      if (picked != null && picked != _selectedNagTime) {
                        setState(() {
                          _selectedNagTime = picked;
                          _nagTimeController.text = picked.format(context);
                        });
                      }
                    },
                    validator: (value) {
                      if (_notificationEnabled &&
                          (value == null || value.isEmpty)) {
                        return 'Please select a time';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _nagMessageController,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Message',
                      hintText: 'e.g. Time to do your daily reading!',
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final tempItem = DailyThing(
                        name: _nameController.text.isNotEmpty
                            ? _nameController.text
                            : 'Test Item',
                        nagTime: _selectedNagTime != null
                            ? DateTime.now().copyWith(
                                hour: _selectedNagTime!.hour,
                                minute: _selectedNagTime!.minute,
                              )
                            : null,
                        nagMessage: _nagMessageController.text.isNotEmpty
                            ? _nagMessageController.text
                            : null,
                        itemType: _selectedItemType,
                        startDate: DateTime.now(),
                        startValue: 0,
                        duration: 1,
                        endValue: 1,
                        notificationEnabled: true,
                      );
                      await NotificationService().testNotification(tempItem);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                                'Test notification scheduled in 3 seconds'),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.notifications_active),
                    label: const Text('Test Notification'),
                  ),
                ],
                if (_selectedItemType == ItemType.minutes ||
                    _selectedItemType == ItemType.stopwatch) ...[
                  const SizedBox(height: 24),
                  Text(
                    'Bells',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildBellPicker(
                    label: 'Start bell',
                    controller: _startBellSoundController,
                    selectedPath: _selectedStartBellSoundPath,
                    onSelected: (path) => setState(() {
                      _selectedStartBellSoundPath = path;
                      _startBellSoundController.text = path.split('/').last;
                    }),
                  ),
                  if (_selectedItemType == ItemType.minutes) ...[
                    const SizedBox(height: 8),
                    _buildBellPicker(
                      label: 'End bell',
                      controller: _bellSoundController,
                      selectedPath: _selectedBellSoundPath,
                      onSelected: (path) => setState(() {
                        _selectedBellSoundPath = path;
                        _bellSoundController.text = path.split('/').last;
                      }),
                    ),
                  ],
                  const SizedBox(height: 8),
                  _buildBellPicker(
                    label: 'Subdivision bell',
                    controller: _subdivisionBellSoundController,
                    selectedPath: _selectedSubdivisionBellSoundPath,
                    onSelected: (path) => setState(() {
                      _selectedSubdivisionBellSoundPath = path;
                      _subdivisionBellSoundController.text =
                          path.split('/').last;
                    }),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      SizedBox(
                        width: 160,
                        child: TextFormField(
                          controller: _subdivisionsController,
                          decoration: InputDecoration(
                            labelText: _selectedItemType == ItemType.minutes
                                ? 'Subdivisions'
                                : 'Bell every (min)',
                            hintText: _selectedItemType == ItemType.minutes
                                ? 'e.g. 2'
                                : 'e.g. 5',
                          ),
                          keyboardType: TextInputType.number,
                          validator: (value) {
                            if (value != null && value.isNotEmpty) {
                              final subdivisions = int.tryParse(value);
                              if (subdivisions == null || subdivisions < 1) {
                                return 'Must be a positive number';
                              }
                            }
                            return null;
                          },
                          onChanged: (value) {
                            if (value.isNotEmpty) {
                              final subdivisions = int.tryParse(value);
                              if (subdivisions != null &&
                                  subdivisions >=
                                      (_selectedItemType == ItemType.minutes
                                          ? 2
                                          : 1) &&
                                  _selectedSubdivisionBellSoundPath == null) {
                                _selectedSubdivisionBellSoundPath =
                                    'assets/bells/bell3.mp3';
                                _subdivisionBellSoundController.text =
                                    'bell3.mp3';
                              }
                            }
                            setState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                      if (_selectedItemType == ItemType.minutes)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 12.0),
                            child: Text(
                              '${_subdivisionsController.text} x ${(_subdivisionsController.text.isNotEmpty && int.tryParse(_subdivisionsController.text) != null && int.parse(_subdivisionsController.text) > 0) ? TimeConverter.toMmSsString(_todayValue / int.parse(_subdivisionsController.text)) : '0:00'} = ${TimeConverter.toMmSsString(_todayValue)}',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 24),
                TextFormField(
                  controller: _notesController,
                  decoration: const InputDecoration(
                    labelText: 'Notes',
                    hintText: 'Add any notes here...',
                  ),
                  keyboardType: TextInputType.multiline,
                  maxLines: null,
                  textCapitalization: Platform.isAndroid
                      ? TextCapitalization.words
                      : TextCapitalization.none,
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    if (widget.dailyThing == null) ...[
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed: _submitDailyItem,
                        child: const Text('Add'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // A new item keeps the old flow: back discards, Add saves. An existing
    // item saves when the user leaves through the back arrow or the back
    // gesture; Cancel still discards.
    if (widget.dailyThing == null) {
      return screen;
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || _isSubmitting) return;
        if (_formSnapshot() == _openedForm &&
            _parentSequenceId == _openedParentSequenceId) {
          Navigator.of(context).pop();
        } else if (_formKey.currentState!.validate()) {
          _submitDailyItem();
        } else if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Fix the highlighted fields to save')));
        }
      },
      child: screen,
    );
  }
}
