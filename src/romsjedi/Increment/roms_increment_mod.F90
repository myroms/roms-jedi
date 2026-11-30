! (C) Copyright 2020-2026 UCAR
!
! This software is licensed under the terms of the Apache Licence Version 2.0
! which can be obtained at http://www.apache.org/licenses/LICENSE-2.0.
!
!>
!! \brief    **Increment** Class Fortran ROMS-JEDI interface
!!
!! \details  It implements several methods in each field of the **Increment**
!!           object, such as mathematical and algebraic operations, reading,
!!           and writing. Thus, there is a fair amount of overlap with the
!!           **Fields** and **State** objects.
!!
!! \author   Hernan G. Arango (Rutgers University)
!! \date     October 2021

MODULE roms_increment_mod

USE kinds,                      ONLY : kind_real

USE fckit_configuration_module, ONLY : fckit_configuration
USE fckit_mpi_module,           ONLY : fckit_mpi_comm
USE oops_variables_mod,         ONLY : oops_variables
USE random_mod,                 ONLY : normal_distribution

!> ROMS-JEDI interface module association.

USE datetime_mod

USE mod_param,                  ONLY : r2dvar, DOMAIN

!> ROMS-JEDI interface module association.

USE roms_field_mod,             ONLY : roms_field
USE roms_fields_mod,            ONLY : roms_fields
USE roms_fieldsutils_mod,       ONLY : LdebugFields
!USE roms_convert_state_mod
USE roms_geom_mod,              ONLY : roms_geom
USE roms_geomIterator_mod,      ONLY : roms_geomIterator

implicit none

! ------------------------------------------------------------------------------

TYPE, PUBLIC, EXTENDS(roms_fields) :: roms_increment

  CONTAINS

  ! Get/set a single point

  PROCEDURE :: getpoint       => roms_increment_getpoint
  PROCEDURE :: setpoint       => roms_increment_setpoint

  ! Operators

  PROCEDURE :: dirac          => roms_increment_dirac
  PROCEDURE :: random         => roms_increment_random
  PROCEDURE :: schur_product  => roms_increment_schur_product
  PROCEDURE :: schur_quotient => roms_increment_schur_quotient
! PROCEDURE :: convert        => roms_increment_change_resol     ! TODO
  PROCEDURE :: zero_boundary  => roms_increment_zero_boundary

END TYPE roms_increment

! ------------------------------------------------------------------------------

PRIVATE

! Local MPI communicator.

TYPE (fckit_mpi_comm) :: my_comm

! ------------------------------------------------------------------------------
CONTAINS
! ------------------------------------------------------------------------------

! ------------------------------------------------------------------------------
!> Initialize fields with random normal distribution.

SUBROUTINE roms_increment_random (self)

  CLASS (roms_increment), target, intent(inout) :: self    !< Increment object

  TYPE (roms_field), pointer                    :: field

  logical                                       :: Lcomputational
  integer, parameter                            :: rseed = 1
  integer                                       :: Istr, Iend, Jstr, Jend
  integer                                       :: i, k
  real(kind_real), parameter                    :: rmean = 0.0_kind_real
  real(kind_real), parameter                    :: rstd  = 1.0_kind_real

  ! Set switch to initialize computational of data points.

  Lcomputational = .FALSE.

  ! Set random values for Computational or Data points.

  field => NULL()

  DO i = 1, SIZE(self%fields)
    field => self%fields(i)

    field%val = 0.0_kind_real

    IF (Lcomputational) THEN
      Istr = field%bounds%IstrC              ! Computational indices:
      Iend = field%bounds%IendC              !   interior points
      Jstr = field%bounds%JstrC              !   (Adjoint need zero boundaries)
      Jend = field%bounds%JendC
    ELSE
      Istr = field%bounds%IstrD              ! Data indices:
      Iend = field%bounds%IendD              !   interior plus boundary points
      Jstr = field%bounds%JstrD
      Jend = field%bounds%JendD
    END IF

    CALL normal_distribution (field%val(Istr:Iend, Jstr:Jend, :),              &
                              rmean, rstd, rseed)
  END DO

  ! Apply land/sea mask.

  DO i = 1, SIZE(self%fields)
    field => self%fields(i)
    IF (.not.associated(field%mask)) CYCLE
    DO k = 1, field%N
      field%val(:,:,k) = field%val(:,:,k) * field%mask(:,:)
    END DO
  END DO

  IF ( associated(field) ) nullify (field)

END SUBROUTINE roms_increment_random

! ------------------------------------------------------------------------------
!> Perform a Schur product between two sets of increment fields. It multiplies
!> two matrices of the same dimensions element by element.
!

SUBROUTINE roms_increment_schur_product (self, rhs)

  CLASS (roms_increment), intent(inout) :: self       !< Increment object
  CLASS (roms_increment), intent(in   ) :: rhs        !< Increment object

  integer                               :: i

  ! Make sure fields are same name, size, and shape.

  CALL self%check_congruent (rhs)

  ! Compute the Schur Product.

  DO i = 1, SIZE(self%fields)
    self%fields(i)%val = self%fields(i)%val * rhs%fields(i)%val
  END DO

END SUBROUTINE roms_increment_schur_product

! ------------------------------------------------------------------------------
!> Perform a Schur quotient between two sets of increment fields. It divides
!> two matrices of the same dimensions element by element, where finite/0 is
!> an error and 0/0 is zero.

SUBROUTINE roms_increment_schur_quotient (self, rhs)

  CLASS (roms_increment), target, intent(inout) :: self  !< Increment object
  CLASS (roms_increment),         intent(in   ) :: rhs   !< Increment object

  integer                               :: i, j, k, n
  TYPE (roms_field), pointer            :: field

  ! Make sure fields are same name, size, and shape.

  CALL self%check_congruent (rhs)

  ! Compute the Schur Quotient.

  DO n = 1, SIZE(self%fields)

    field => self%fields(n)

    DO j = field%bounds%JstrD, field%bounds%JendD
      DO i = field%bounds%IstrD, field%bounds%IendD
        IF (associated(field%mask)) THEN                    ! masking
          IF (field%mask(i,j) < 1.0_kind_real) CYCLE
        END IF

        DO k = 1, field%N
          IF (ABS(rhs%fields(n)%val(i,j,k) > 0.0_kind_real)) THEN
            field%val(i,j,k) = field%val(i,j,k) / rhs%fields(n)%val(i,j,k)
          ELSE
            field%val(i,j,k) = 0.0_kind_real
          END IF
        END DO
      END DO
    END DO

  END DO

END SUBROUTINE roms_increment_schur_quotient

! ------------------------------------------------------------------------------
!> Get increment fields values at geometry iterator points.

SUBROUTINE roms_increment_getpoint (self, geoiter, values)

  CLASS (roms_increment), target, intent(in   ) :: self      !< Increment object
  TYPE (roms_geomIterator),       intent(in   ) :: geoiter   !< GeometryIterator
  real (kind=kind_real),          intent(inout) :: values(:)

  TYPE (roms_field), pointer                    :: field
  integer                                       :: ic, nf, nk

  ! Get values

  field => NULL()

  ic = 0
  DO nf = 1, SIZE(self%fields)
    field => self%fields(nf)
    SELECT CASE (field%name)
      CASE ('ssh',                                                             &
            'sea_surface_height_above_geoid',                                  &
            'uocn',                                                            &
            'sea_water_x_velocity',                                            &
            'vocn',                                                            &
            'sea_water_y_velocity',                                            &
            'uaocn',                                                           &
            'eastward_sea_water_velocity',                                     &
            'vaocn',                                                           &
            'northward_sea_water_velocity',                                    &
            'tocn',                                                            &
            'sea_water_temperature',                                           &
            'sea_water_potential_temperature',                                 &
            'socn',                                                            &
            'sea_water_salinity')
        nk = field%N
        values(ic+1:ic+nk) = field%val(geoiter%Iindex, geoiter%Jindex,:)
        ic = ic + nk
    END SELECT
  END DO

  IF ( associated(field) ) nullify (field)

END SUBROUTINE roms_increment_getpoint

! ------------------------------------------------------------------------------
!> Set increment fields values from geometry iterator point data.

SUBROUTINE roms_increment_setpoint (self, geoiter, values)

  CLASS (roms_increment), target, intent(inout) :: self      !< Increment object
  TYPE (roms_geomIterator),       intent(in   ) :: geoiter   !< GeometryIterator
  real (kind=kind_real),          intent(in   ) :: values(:)

  TYPE (roms_field), pointer                    :: field
  integer                                       :: ic, nf, nk

  ! Set values

  field => NULL()

  ic = 0
  DO nf = 1, SIZE(self%fields)
    field => self%fields(nf)
    SELECT CASE (field%name)
      CASE ('ssh',                                                             &
            'sea_surface_height_above_geoid',                                  &
            'uocn',                                                            &
            'sea_water_x_velocity',                                            &
            'vocn',                                                            &
            'sea_water_y_velocity',                                            &
            'uaocn',                                                           &
            'eastward_sea_water_velocity',                                     &
            'vaocn',                                                           &
            'northward_sea_water_velocity',                                    &
            'tocn',                                                            &
            'sea_water_temperature',                                           &
            'sea_water_potential_temperature',                                 &
            'socn',                                                            &
            'sea_water_salinity')
        nk = field%N
        field%val(geoiter%Iindex, geoiter%Jindex,:) = values(ic+1:ic+nk)
        ic = ic + nk
    END SELECT
  END DO

  IF ( associated(field) ) nullify (field)

END SUBROUTINE roms_increment_setpoint

! ------------------------------------------------------------------------------
!> Sets Dirac delta function impulses at the specified location(s).

SUBROUTINE roms_increment_dirac (self, f_conf)

  CLASS (roms_increment),            intent(inout) :: self     !< Increment
  TYPE (fckit_configuration), value, intent(in   ) :: f_conf   !< Configuration

  TYPE (roms_field),                       pointer :: field

  integer,                             allocatable :: ixdir(:), iydir(:)
  integer,                             allocatable :: izdir(:)
  integer                                          :: IstrD, IendD, JstrD, JendD
  integer                                          :: n, ndir
  character (len=80),                  allocatable :: ifdir(:)
  character (len=:),                   allocatable :: fieldname(:)

  ! Get Diracs size.

  field => NULL()

  ndir = f_conf%get_size("ixdir")

  IF (( f_conf%get_size("iydir") .ne. ndir ) .or. &
      ( f_conf%get_size("izdir") .ne. ndir ) .or. &
      ( f_conf%get_size("ifdir") .ne. ndir )) THEN
    CALL abor1_ftn ('roms_fields_dirac: inconsistent sizes for '//             &
                    'ixdir, iydir, izdir, and ifdir')
  END IF

  ! Allocation.

  allocate ( ixdir(ndir) )
  allocate ( iydir(ndir) )
  allocate ( izdir(ndir) )
  allocate ( ifdir(ndir) )

  ! Get Diracs delta function impulses locations in terms of (i,j,k) grid cells.

  CALL f_conf%get_or_die ("ixdir", ixdir)
  CALL f_conf%get_or_die ("iydir", iydir)
  CALL f_conf%get_or_die ("izdir", izdir)

  CALL f_conf%get_or_die ("ifdir", fieldname)
  ifdir = fieldname
  DEALLOCATE (fieldname)

  ! Get tile partition bounds.

  IstrD = self%geom%bounds(r2dvar)%IstrD
  IendD = self%geom%bounds(r2dvar)%IendD
  JstrD = self%geom%bounds(r2dvar)%JstrD
  JendD = self%geom%bounds(r2dvar)%JendD

  IF (LdebugFields .and. (my_comm%rank() .eq. 0)) THEN
    PRINT '(a,i0,4(a,i0,1x))', 'ROMS_DEBUG: roms_increment::dirac: tile = ',   &
                               self%geom%tile,                                 &
                               ', IstrD = ', IstrD,                            &
                               ', IendD = ', IendD,                            &
                               ', JstrD = ', JstrD,                            &
                               ', JendD = ', JendD
    PRINT '(2x,a,*(1x,i0,","))', 'ixdir = ', (ixdir(n), n=1,ndir)
    PRINT '(2x,a,*(1x,i0,","))', 'iydir = ', (iydir(n), n=1,ndir)
    PRINT '(2x,a,*(1x,i0,","))', 'izdir = ', (izdir(n), n=1,ndir)
    PRINT '(2x,a,*(1x,a ,","))', 'ifdir = ', (TRIM(ifdir(n)), n=1,ndir)
  END IF

  ! Setup Diracs.

  CALL self%zeros ()

  DO n=1,ndir

    ! Skip this index if not in the bounds of this parallel partition.

    IF ((ixdir(n) > IendD) .or. (ixdir(n) < IstrD)) CYCLE
    IF ((iydir(n) > JendD) .or. (iydir(n) < JstrD)) CYCLE

    field => null()

    CALL self%get (TRIM(ifdir(n)), field)

    field%val(ixdir(n),iydir(n),izdir(n)) = 1.0_kind_real

  END DO

  IF ( associated(field) ) nullify (field)

END SUBROUTINE roms_increment_dirac

! ------------------------------------------------------------------------------
!>  Spatially interpolate increment object to SELF geometry using source RHS
!!  geometry. The number of vertical levels between source and target geometries
!!  must be the same.

SUBROUTINE roms_increment_change_resol (self, rhs)

  CLASS (roms_increment),         intent(inout) :: self   !> Target grid/values
  CLASS (roms_increment), target, intent(in   ) :: rhs    !> Source grid/values

! TYPE (roms_convertstate_type)         :: convert_state
  TYPE (roms_field),            pointer :: field1, field2

  integer                               :: n

! CALL rhs%get ("hocn", hocn1)
! CALL self%get ("hocn", hocn2)

! CALL convert_state%setup (rhs%geom, self%geom, hocn1, hocn2)

  DO n = 1, SIZE(rhs%fields)
    field1 => rhs%fields(n)
    CALL self%get (TRIM(field1%name), field2)
!   CALL convert_state%change_resol2d (field1, field2, rhs%geom, self%geom)
  END DO

! CALL convert_state%clean ()

END SUBROUTINE roms_increment_change_resol

! ------------------------------------------------------------------------------
!>  Sets zero lateral boundary to increment fields vector. If the increment
!   is initilized with random values, it is advantegeos the set lateral
!   boundary conditions for proper procession in ROMS TLM and ADM kernels.

SUBROUTINE roms_increment_zero_boundary (self)

  CLASS (roms_increment), intent(inout) :: self     !< Increment fields

  integer                               :: i, ng, tile
  integer                               :: IstrC, IendC, JstrC, JendC

  ! Initialize.

  ng   = self%geom%ng
  tile = self%geom%tile

  ! Apply zero lateral boundary conditions.

  DO i = 1, SIZE(self%fields)

    IstrC = self%fields(i)%bounds%IstrC
    IendC = self%fields(i)%bounds%IendC
    JstrC = self%fields(i)%bounds%JstrC
    JendC = self%fields(i)%bounds%JendC

    IF (DOMAIN(ng)%Western_Edge(tile)) THEN
      self%fields(i)%val(IstrC-1, JstrC:JendC, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%Eastern_Edge(tile)) THEN
      self%fields(i)%val(IendC+1, JstrC:JendC, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%Southern_Edge(tile)) THEN
      self%fields(i)%val(IstrC:IendC, JstrC-1, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%Northern_Edge(tile)) THEN
      self%fields(i)%val(IstrC:IendC, JendC+1, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%SouthWest_Corner(tile)) THEN
      self%fields(i)%val(IstrC-1, JstrC-1, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%SouthEast_Corner(tile)) THEN
      self%fields(i)%val(IendC+1, JstrC-1, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%NorthWest_Corner(tile)) THEN
      self%fields(i)%val(IstrC-1, JendC+1, :) = 0.0_kind_real
    END IF

    IF (DOMAIN(ng)%NorthEast_Corner(tile)) THEN
      self%fields(i)%val(IendC+1, JendC+1, :) = 0.0_kind_real
    END IF

  END DO

END SUBROUTINE roms_increment_zero_boundary

END MODULE roms_increment_mod
